use super::*;
use pc_http::upload::{UploadObserver, UploadedAttachment};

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
