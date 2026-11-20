//! The staged attachment upload: ask Discord where to put a file, PUT the bytes to that
//! address, then send the message that names the stored file.
//!
//! This is a different flow from the one-shot multipart upload in `lib.rs`. Multipart caps a
//! request at the local ceiling, while the staged flow lets Discord hand out a storage address
//! that accepts a much larger body. The client keeps the whole file in memory either way, so
//! the local ceiling here is a memory guard, not a protocol limit.

use crate::{Error, HttpClient, UploadAttachment, validate_id};
use pc_transport::{HttpHeader, HttpRequest};

/// The most files one staged message may carry.
pub const MAX_STAGED_ATTACHMENTS: usize = 10;
/// The largest single file this client will hold in memory for a staged upload. Discord's own
/// ceiling depends on the guild's boost tier and is higher.
pub const MAX_STAGED_BYTES: usize = 100 * 1024 * 1024;
/// The only host Discord hands out for staged uploads. Anything else is refused rather than
/// sent the file.
pub const UPLOAD_HOST: &str = "discord-attachments-uploads-prd.storage.googleapis.com";
/// The staged upload is a large body, so it gets its own timeout.
const UPLOAD_TIMEOUT_MS: u32 = 300_000;

/// One file Discord has agreed to receive: the id the client chose, the address to PUT to, and
/// the name the stored object will carry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StagedAttachment {
    pub id: u32,
    pub upload_url: String,
    pub upload_filename: String,
}

/// One file that has been stored and can be named in a message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UploadedAttachment {
    pub id: u32,
    pub filename: String,
    pub uploaded_filename: String,
}

/// The content type Discord records for a staged file. The web client labels everything as
/// opaque bytes, so this only feeds the staging request's metadata.
pub fn upload_content_type(filename: &str) -> &'static str {
    let extension = filename
        .rsplit_once('.')
        .map(|(_, extension)| extension.to_ascii_lowercase())
        .unwrap_or_default();
    match extension.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "mp3" => "audio/mpeg",
        "ogg" => "audio/ogg",
        "wav" => "audio/wav",
        "pdf" => "application/pdf",
        "txt" => "text/plain",
        "zip" => "application/zip",
        _ => "application/octet-stream",
    }
}

/// Reject a storage address that is not the Discord upload host over https on the default
/// port. A file is about to be sent there, so a wrong host must fail before the bytes leave.
fn validate_upload_url(value: &str) -> Result<(), Error> {
    if value.is_empty() || value.len() > 4096 || value.chars().any(char::is_control) {
        return Err(Error::InvalidUploadUrl);
    }
    let rest = value
        .strip_prefix("https://")
        .ok_or(Error::InvalidUploadUrl)?;
    if rest.contains('#') || rest.contains('@') {
        return Err(Error::InvalidUploadUrl);
    }
    let authority = rest.split('/').next().unwrap_or_default();
    let (host, port) = match authority.rsplit_once(':') {
        Some((host, port)) => (host, Some(port)),
        None => (authority, None),
    };
    if host != UPLOAD_HOST {
        return Err(Error::InvalidUploadUrl);
    }
    if port.is_some_and(|port| port != "443") {
        return Err(Error::InvalidUploadUrl);
    }
    Ok(())
}

/// Read the staging answer. Discord returns one entry per requested file, in the same order,
/// and an entry that cannot be used rejects the whole batch: a partial upload would leave the
/// message naming a file that was never stored.
fn staged_attachments(
    body: &serde_json::Value,
    expected: usize,
) -> Result<Vec<StagedAttachment>, Error> {
    let entries = body
        .get("attachments")
        .and_then(|value| value.as_array())
        .ok_or(Error::InvalidResponse)?;
    if entries.len() != expected {
        return Err(Error::InvalidResponse);
    }
    let mut staged = Vec::with_capacity(expected);
    for (index, entry) in entries.iter().enumerate() {
        let upload_url = entry
            .get("upload_url")
            .and_then(|value| value.as_str())
            .ok_or(Error::InvalidResponse)?;
        validate_upload_url(upload_url)?;
        let upload_filename = entry
            .get("upload_filename")
            .and_then(|value| value.as_str())
            .filter(|name| !name.is_empty() && name.chars().count() <= 1024)
            .ok_or(Error::InvalidResponse)?;
        // The id comes back as a string; a number is accepted too, since the field is opaque.
        let id = match entry.get("id") {
            Some(serde_json::Value::String(text)) => text.parse::<u32>().ok(),
            Some(value) => value.as_u64().and_then(|value| u32::try_from(value).ok()),
            None => Some(index as u32),
        }
        .ok_or(Error::InvalidResponse)?;
        staged.push(StagedAttachment {
            id,
            upload_url: upload_url.to_owned(),
            upload_filename: upload_filename.to_owned(),
        });
    }
    Ok(staged)
}

impl HttpClient {
    /// Ask Discord where to put each file. Nothing is uploaded yet; the answer names one
    /// storage address per file.
    pub async fn stage_attachments(
        &self,
        channel: u64,
        files: &[UploadAttachment],
    ) -> Result<Vec<StagedAttachment>, Error> {
        validate_id(channel)?;
        if files.is_empty() || files.len() > MAX_STAGED_ATTACHMENTS {
            return Err(Error::InvalidAttachmentCount);
        }
        let mut entries = Vec::with_capacity(files.len());
        for (index, file) in files.iter().enumerate() {
            if file.filename.is_empty()
                || file.filename.len() > 255
                || file.filename.chars().any(char::is_control)
            {
                return Err(Error::InvalidAttachmentFilename);
            }
            if file.bytes.len() > MAX_STAGED_BYTES {
                return Err(Error::AttachmentTooLarge);
            }
            entries.push(serde_json::json!({
                "id": index.to_string(),
                "filename": file.filename,
                "file_size": file.bytes.len(),
                "is_clip": false,
                "original_content_type": upload_content_type(&file.filename),
            }));
        }
        let body = serde_json::json!({ "files": entries });
        let answer: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/attachments"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        staged_attachments(&answer, files.len())
    }

    /// PUT one file's bytes to the address the staging answer named. The storage host takes no
    /// authorization header, so this bypasses the authenticated request path.
    pub async fn upload_staged(
        &self,
        staged: &StagedAttachment,
        bytes: &[u8],
    ) -> Result<(), Error> {
        validate_upload_url(&staged.upload_url)?;
        if bytes.len() > MAX_STAGED_BYTES {
            return Err(Error::AttachmentTooLarge);
        }
        if *self.cancelled.borrow() {
            return Err(Error::Cancelled);
        }
        let response = self
            .transport
            .send(HttpRequest {
                method: "PUT".into(),
                url: staged.upload_url.clone(),
                headers: vec![
                    HttpHeader {
                        name: "Content-Type".into(),
                        value: "application/octet-stream".into(),
                    },
                    HttpHeader {
                        name: "Content-Length".into(),
                        value: bytes.len().to_string(),
                    },
                ],
                body: Some(bytes.to_vec()),
                timeout_ms: Some(UPLOAD_TIMEOUT_MS),
            })
            .await
            .map_err(|_| Error::Transport)?;
        if !(200..300).contains(&response.status) {
            return Err(Error::UploadRejected);
        }
        Ok(())
    }

    /// Send a message that names already-stored files. The `attachments` array carries the id
    /// the client chose, the original filename and the stored name.
    #[allow(clippy::too_many_arguments)]
    pub async fn send_message_with_uploaded_attachments(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        uploaded: &[UploadedAttachment],
        silent: bool,
        tts: bool,
    ) -> Result<pc_model::Message, Error> {
        validate_id(channel)?;
        if uploaded.is_empty() || uploaded.len() > MAX_STAGED_ATTACHMENTS {
            return Err(Error::InvalidAttachmentCount);
        }
        let mut body = serde_json::json!({
            "content": content,
            "nonce": nonce,
            "enforce_nonce": true,
            "attachments": uploaded
                .iter()
                .map(|file| serde_json::json!({
                    "id": file.id.to_string(),
                    "filename": file.filename,
                    "uploaded_filename": file.uploaded_filename,
                }))
                .collect::<Vec<_>>(),
        });
        if let Some(id) = reply_to {
            body["message_reference"] = serde_json::json!({ "message_id": id.to_string() });
        }
        if silent {
            body["flags"] = serde_json::json!(crate::SUPPRESS_NOTIFICATIONS);
        }
        if tts {
            body["tts"] = serde_json::json!(true);
        }
        self.request(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn file(name: &str, bytes: &[u8]) -> UploadAttachment {
        UploadAttachment {
            filename: name.into(),
            bytes: bytes.to_vec(),
        }
    }

    #[tokio::test]
    async fn staging_names_every_file_and_reads_the_storage_address() {
        let (client, fake) = client(vec![response(
            200,
            json!({"attachments": [
                {"id": "0", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/a?x=1",
                 "upload_filename": "0/report.pdf"},
                {"id": "1", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/b",
                 "upload_filename": "1/photo.png"}
            ]}),
            &[],
        )]);
        let staged = client
            .stage_attachments(5, &[file("report.pdf", b"one"), file("photo.png", b"two")])
            .await
            .unwrap();
        assert_eq!(staged.len(), 2);
        assert_eq!(staged[0].id, 0);
        assert_eq!(staged[0].upload_filename, "0/report.pdf");
        assert_eq!(staged[1].id, 1);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/5/attachments"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["files"][0]["id"], json!("0"));
        assert_eq!(body["files"][0]["filename"], json!("report.pdf"));
        assert_eq!(body["files"][0]["file_size"], json!(3));
        assert_eq!(body["files"][0]["is_clip"], json!(false));
        assert_eq!(
            body["files"][0]["original_content_type"],
            json!("application/pdf")
        );
        assert_eq!(
            body["files"][1]["original_content_type"],
            json!("image/png")
        );
    }

    #[tokio::test]
    async fn staging_rejects_a_short_or_foreign_answer() {
        for answer in [
            json!({"attachments": []}),
            json!({"attachments": [
                {"id": "0", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/a",
                 "upload_filename": "0/a"},
                {"id": "1", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/b",
                 "upload_filename": "1/b"}
            ]}),
            json!({"attachments": [
                {"id": "0", "upload_url": "https://evil.example/a", "upload_filename": "0/a"}
            ]}),
            json!({"attachments": [
                {"id": "0", "upload_url": "http://discord-attachments-uploads-prd.storage.googleapis.com/a",
                 "upload_filename": "0/a"}
            ]}),
            json!({"attachments": [
                {"id": "0", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com:8443/a",
                 "upload_filename": "0/a"}
            ]}),
            json!({"attachments": [
                {"id": "0", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/a",
                 "upload_filename": ""}
            ]}),
            json!({"attachments": [
                {"id": "0", "upload_url": "https://discord-attachments-uploads-prd.storage.googleapis.com/a"}
            ]}),
        ] {
            let (client, _fake) = client(vec![response(200, answer.clone(), &[])]);
            let result = client.stage_attachments(5, &[file("a.png", b"x")]).await;
            assert!(
                matches!(
                    result,
                    Err(Error::InvalidResponse) | Err(Error::InvalidUploadUrl)
                ),
                "{answer} should be rejected, got {result:?}"
            );
        }
    }

    #[tokio::test]
    async fn staging_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.stage_attachments(0, &[file("a.png", b"x")]).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.stage_attachments(5, &[]).await,
            Err(Error::InvalidAttachmentCount)
        ));
        assert!(matches!(
            client.stage_attachments(5, &[file("", b"x")]).await,
            Err(Error::InvalidAttachmentFilename)
        ));
        assert!(matches!(
            client.stage_attachments(5, &[file("a\nb.png", b"x")]).await,
            Err(Error::InvalidAttachmentFilename)
        ));
        let too_many: Vec<_> = (0..MAX_STAGED_ATTACHMENTS + 1)
            .map(|index| file(&format!("{index}.png"), b"x"))
            .collect();
        assert!(matches!(
            client.stage_attachments(5, &too_many).await,
            Err(Error::InvalidAttachmentCount)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
    }

    #[tokio::test]
    async fn uploading_puts_the_bytes_without_an_authorization_header() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        let staged = StagedAttachment {
            id: 0,
            upload_url: "https://discord-attachments-uploads-prd.storage.googleapis.com/a?x=1"
                .into(),
            upload_filename: "0/a.png".into(),
        };
        client.upload_staged(&staged, b"bytes").await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PUT");
        assert_eq!(requests[0].1.url, staged.upload_url);
        assert_eq!(requests[0].1.body.as_deref(), Some(&b"bytes"[..]));
        assert!(
            requests[0]
                .1
                .headers
                .iter()
                .all(|header| header.name != "Authorization"),
            "the storage host must not receive the account token"
        );
        assert!(requests[0].1.headers.iter().any(|header| {
            header.name == "Content-Type" && header.value == "application/octet-stream"
        }));
    }

    #[tokio::test]
    async fn uploading_refuses_a_foreign_address_and_a_rejected_put() {
        let (client, fake) = client(vec![response(403, json!({}), &[])]);
        let foreign = StagedAttachment {
            id: 0,
            upload_url: "https://evil.example/a".into(),
            upload_filename: "0/a.png".into(),
        };
        assert!(matches!(
            client.upload_staged(&foreign, b"x").await,
            Err(Error::InvalidUploadUrl)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
        let staged = StagedAttachment {
            id: 0,
            upload_url: "https://discord-attachments-uploads-prd.storage.googleapis.com/a".into(),
            upload_filename: "0/a.png".into(),
        };
        assert!(matches!(
            client.upload_staged(&staged, b"x").await,
            Err(Error::UploadRejected)
        ));
    }

    #[tokio::test]
    async fn sending_names_the_stored_file_and_keeps_the_message_fields() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"9","channel_id":"5","author":{"id":"1"},"timestamp":"2026-01-01T00:00:00Z"}),
            &[],
        )]);
        let uploaded = [UploadedAttachment {
            id: 0,
            filename: "report.pdf".into(),
            uploaded_filename: "0/report.pdf".into(),
        }];
        let message = client
            .send_message_with_uploaded_attachments(
                5,
                "hi".into(),
                "n".into(),
                Some(7),
                &uploaded,
                false,
                false,
            )
            .await
            .unwrap();
        assert_eq!(message.id.0, 9);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/5/messages"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["content"], json!("hi"));
        assert_eq!(body["nonce"], json!("n"));
        assert_eq!(body["enforce_nonce"], json!(true));
        assert_eq!(body["message_reference"]["message_id"], json!("7"));
        assert_eq!(body["attachments"][0]["id"], json!("0"));
        assert_eq!(body["attachments"][0]["filename"], json!("report.pdf"));
        assert_eq!(
            body["attachments"][0]["uploaded_filename"],
            json!("0/report.pdf")
        );
    }

    #[tokio::test]
    async fn sending_rejects_an_empty_batch_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .send_message_with_uploaded_attachments(
                    5,
                    "hi".into(),
                    "n".into(),
                    None,
                    &[],
                    false,
                    false
                )
                .await,
            Err(Error::InvalidAttachmentCount)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
    }

    #[test]
    fn the_content_type_follows_the_extension() {
        assert_eq!(upload_content_type("a.PNG"), "image/png");
        assert_eq!(upload_content_type("a.jpeg"), "image/jpeg");
        assert_eq!(upload_content_type("a.mp4"), "video/mp4");
        assert_eq!(upload_content_type("a.pdf"), "application/pdf");
        assert_eq!(upload_content_type("a.unknown"), "application/octet-stream");
        assert_eq!(
            upload_content_type("noextension"),
            "application/octet-stream"
        );
    }
}
