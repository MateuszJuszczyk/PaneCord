use super::*;
use base64::{Engine, engine::general_purpose::STANDARD};
use pc_http::upload::{UploadObserver, UploadedAttachment};

/// Ogg Opus voice message encoded from PCM via the bundled `libopus`.
#[derive(Clone, Debug, uniffi::Record)]
pub struct EncodedVoiceMessage {
    pub ogg_bytes: Vec<u8>,
    pub duration_secs: f64,
    pub waveform_base64: String,
}

/// Encode mono 16-bit PCM at `sample_rate` Hz into an RFC 7845 Ogg Opus stream.
#[uniffi::export]
pub fn encode_voice_message_pcm(
    pcm: Vec<i16>,
    sample_rate: u32,
) -> Result<EncodedVoiceMessage, CoreError> {
    let encoded = pc_voice::voice_message::encode_ogg_opus(&pcm, sample_rate).map_err(|error| {
        CoreError::InvalidState {
            message: error.to_string(),
        }
    })?;
    Ok(EncodedVoiceMessage {
        ogg_bytes: encoded.ogg_bytes,
        duration_secs: encoded.duration_secs,
        waveform_base64: STANDARD.encode(&encoded.waveform),
    })
}

/// One observer belongs to one composer send attempt, including any rate-limit replays.
#[uniffi::export(foreign)]
pub trait AttachmentUploadObserver: Send + Sync {
    fn update(&self, part: u32, attempt: u32, sent: u64, total: u64);
}

/// One physical request. URLSession reports cumulative bytes written to this request only.
#[derive(uniffi::Object)]
pub struct UploadBodyProgress(pub(crate) pc_transport::BodyProgress);

#[uniffi::export]
impl UploadBodyProgress {
    pub fn report(&self, sent: u64) {
        (self.0)(sent);
    }
}

#[derive(uniffi::Object)]
pub struct AttachmentTransfer {
    observer: Arc<dyn AttachmentUploadObserver>,
    cancelled: tokio::sync::watch::Sender<bool>,
}

#[uniffi::export]
impl AttachmentTransfer {
    #[uniffi::constructor]
    pub fn new(observer: Arc<dyn AttachmentUploadObserver>) -> Arc<Self> {
        Arc::new(Self {
            observer,
            cancelled: tokio::sync::watch::channel(false).0,
        })
    }

    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
}

impl AttachmentTransfer {
    fn observe(&self, part: u32) -> UploadObserver {
        let observer = self.observer.clone();
        Arc::new(move |attempt, sent, total| observer.update(part, attempt, sent, total))
    }
}

#[uniffi::export]
impl PaneClient {
    #[allow(clippy::too_many_arguments)]
    pub async fn send_attachment_batch(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadFile>,
        silent: bool,
        tts: bool,
        staged: bool,
        transfer: Option<Arc<AttachmentTransfer>>,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let files: Vec<_> = files
                .into_iter()
                .map(|file| pc_http::UploadAttachment {
                    filename: file.filename,
                    bytes: file.bytes,
                    duration_secs: file.duration_secs,
                    waveform: file.waveform,
                })
                .collect();
            let send = async {
                if staged {
                    let slots = rest.stage_attachments(channel, &files).await?;
                    let mut uploaded = Vec::with_capacity(slots.len());
                    for (slot, file) in slots.into_iter().zip(files) {
                        let observer = transfer.as_ref().map(|t| t.observe(slot.id));
                        rest.upload_staged_with_progress(&slot, file.bytes, observer)
                            .await?;
                        uploaded.push(UploadedAttachment {
                            id: slot.id,
                            filename: file.filename,
                            uploaded_filename: slot.upload_filename,
                            duration_secs: file.duration_secs,
                            waveform: file.waveform,
                        });
                    }
                    rest.send_message_with_uploaded_attachments(
                        channel, content, nonce, reply_to, &uploaded, silent, tts,
                    )
                    .await
                } else {
                    let observer = transfer.as_ref().map(|t| t.observe(0));
                    rest.send_message_with_attachment_progress(
                        channel, content, nonce, reply_to, files, silent, tts, observer,
                    )
                    .await
                }
            };
            let message = if let Some(transfer) = &transfer {
                let mut cancelled = transfer.cancelled.subscribe();
                tokio::select! {
                    biased;
                    _ = cancelled.wait_for(|value| *value) => return Err(CoreError::Cancelled),
                    result = send => result,
                }
            } else {
                send.await
            }
            .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_voice_message_pcm_returns_ogg_and_base64_waveform() {
        let pcm: Vec<i16> = (0..4_800)
            .map(|i| {
                ((i as f64 * 440.0 * 2.0 * std::f64::consts::PI / 48_000.0).sin() * 12_000.0) as i16
            })
            .collect();
        let encoded = encode_voice_message_pcm(pcm, 48_000).unwrap();
        assert!(encoded.ogg_bytes.starts_with(b"OggS"));
        assert!((encoded.duration_secs - 0.1).abs() < 1e-6);
        let decoded = STANDARD.decode(&encoded.waveform_base64).unwrap();
        assert_eq!(decoded.len(), pc_voice::voice_message::MAX_WAVEFORM_BUCKETS);
        assert!(decoded.iter().any(|&v| v > 150));
    }

    struct VoiceUploadHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for VoiceUploadHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.url.ends_with("/attachments") {
                serde_json::json!({
                    "attachments": [{
                        "id": "0",
                        "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/0/voice-message.ogg",
                        "upload_filename": "0/voice-message.ogg"
                    }]
                })
                .to_string()
                .into_bytes()
            } else if request
                .url
                .starts_with("https://discord-attachments-uploads-prd.")
            {
                vec![]
            } else {
                serde_json::json!({
                    "id": "99",
                    "channel_id": "5",
                    "author": {"id": "1"},
                    "timestamp": "2026-01-01T00:00:00Z",
                    "flags": pc_http::IS_VOICE_MESSAGE
                })
                .to_string()
                .into_bytes()
            };
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body,
            })
        }
    }

    struct NoopWs;

    #[async_trait::async_trait]
    impl WsTransport for NoopWs {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline voice upload fixture must not connect")
        }
    }

    #[tokio::test]
    async fn send_attachment_batch_forwards_voice_metadata_in_staged_path() {
        let http = Arc::new(VoiceUploadHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(NoopWs),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .send_attachment_batch(
                5,
                String::new(),
                "vn".into(),
                None,
                vec![UploadFile {
                    filename: "voice-message.ogg".into(),
                    bytes: b"OggS".to_vec(),
                    duration_secs: Some(1.25),
                    waveform: Some("AQID".into()),
                }],
                false,
                false,
                true,
                None,
            )
            .await
            .unwrap();
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3, "stage, upload, send");
        let sent_body: serde_json::Value =
            serde_json::from_slice(requests[2].body.as_deref().unwrap()).unwrap();
        assert_eq!(
            sent_body["flags"],
            serde_json::json!(pc_http::IS_VOICE_MESSAGE)
        );
        assert_eq!(
            sent_body["attachments"][0]["duration_secs"],
            serde_json::json!(1.25)
        );
        assert_eq!(
            sent_body["attachments"][0]["waveform"],
            serde_json::json!("AQID")
        );
    }
}
