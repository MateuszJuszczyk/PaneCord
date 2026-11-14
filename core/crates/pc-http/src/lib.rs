//! Authenticated Discord REST client over an injected transport.
pub mod poll_actions;
pub mod thread_actions;

use pc_transport::{Http, HttpHeader, HttpRequest, HttpResponse};
use serde::de::DeserializeOwned;
use std::{
    collections::{HashMap, VecDeque},
    sync::Arc,
    time::Duration,
};
use tokio::sync::Mutex;
use tokio::time::Instant;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("authentication rejected (HTTP {status}, code {code:?}): {message}")]
    AuthInvalid {
        status: u16,
        code: Option<i64>,
        message: String,
    },
    #[error("rate limited (HTTP {status}, code {code:?}): {message}")]
    RateLimited {
        status: u16,
        code: Option<i64>,
        message: String,
        retry_after_ms: u64,
        global: bool,
    },
    #[error("HTTP {status}, code {code:?}: {message}")]
    Http {
        status: u16,
        code: Option<i64>,
        message: String,
    },
    #[error("transport failed")]
    Transport,
    #[error("invalid response")]
    InvalidResponse,
    #[error("invalid or self-targeted user ID")]
    InvalidUserId,
    #[error("limit must be between 1 and 100")]
    InvalidLimit,
    #[error("search index unavailable; retry after {retry_after_ms} ms")]
    SearchIndexing { retry_after_ms: u64 },
    #[error("invalid search offset")]
    InvalidSearchOffset,
    #[error("request cancelled")]
    Cancelled,
    #[error("attachment count must be between 1 and 10")]
    InvalidAttachmentCount,
    #[error("invalid attachment filename")]
    InvalidAttachmentFilename,
    #[error("attachment exceeds local size limit")]
    AttachmentTooLarge,
    #[error("multipart body exceeds local size limit")]
    MultipartTooLarge,
    #[error("attachment content collides with multipart boundaries")]
    MultipartBoundaryCollision,
}

/// Local safety limits; Discord may enforce lower limits for a particular request.
pub const MAX_ATTACHMENT_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_MULTIPART_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_ATTACHMENTS: usize = 10;

/// An already-loaded file. This client never reads attachment paths.
#[derive(Debug, Clone)]
pub struct UploadAttachment {
    pub filename: String,
    pub bytes: Vec<u8>,
}

fn multipart_body(
    content: String,
    nonce: String,
    reply_to: Option<u64>,
    files: &[UploadAttachment],
) -> Result<(String, Vec<u8>), Error> {
    if files.is_empty() || files.len() > MAX_ATTACHMENTS {
        return Err(Error::InvalidAttachmentCount);
    }
    // Reject header delimiters, paths and control characters rather than escaping them.
    for file in files {
        if file.filename.is_empty()
            || file.filename.len() > 255
            || file
                .filename
                .chars()
                .any(|c| c.is_control() || matches!(c, '"' | '\\' | '/'))
        {
            return Err(Error::InvalidAttachmentFilename);
        }
        if file.bytes.len() > MAX_ATTACHMENT_BYTES {
            return Err(Error::AttachmentTooLarge);
        }
    }
    if files
        .iter()
        .fold(0usize, |sum, f| sum.saturating_add(f.bytes.len()))
        .saturating_add(content.len())
        .saturating_add(nonce.len())
        > MAX_MULTIPART_BYTES
    {
        return Err(Error::MultipartTooLarge);
    }
    if content.len().saturating_add(nonce.len()) > MAX_MULTIPART_BYTES {
        return Err(Error::MultipartTooLarge);
    }
    let mut payload = serde_json::json!({"content":content,"nonce":nonce,"enforce_nonce":true,
        "attachments":files.iter().enumerate().map(|(id, f)| serde_json::json!({"id":id,"filename":f.filename})).collect::<Vec<_>>()});
    if let Some(id) = reply_to {
        payload["message_reference"] = serde_json::json!({"message_id":id.to_string()});
    }
    let payload = payload.to_string();
    // A candidate absent from every part cannot be interpreted as a delimiter.
    let boundary = (0u64..16)
        .map(|n| format!("panecord-boundary-{n}"))
        .find(|candidate| {
            !payload.contains(candidate)
                && files.iter().all(|f| {
                    !f.filename.contains(candidate)
                        && !f
                            .bytes
                            .windows(candidate.len())
                            .any(|w| w == candidate.as_bytes())
                })
        })
        .ok_or(Error::MultipartBoundaryCollision)?;
    let mut body = Vec::new();
    fn append(body: &mut Vec<u8>, bytes: &[u8]) -> Result<(), Error> {
        if body.len().saturating_add(bytes.len()) > MAX_MULTIPART_BYTES {
            return Err(Error::MultipartTooLarge);
        }
        body.extend_from_slice(bytes);
        Ok(())
    }
    append(&mut body, format!("--{boundary}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n").as_bytes())?;
    for (index, file) in files.iter().enumerate() {
        append(&mut body, format!("--{boundary}\r\nContent-Disposition: form-data; name=\"files[{index}]\"; filename=\"{}\"\r\nContent-Type: application/octet-stream\r\n\r\n", file.filename).as_bytes())?;
        append(&mut body, &file.bytes)?;
        append(&mut body, b"\r\n")?;
    }
    append(&mut body, format!("--{boundary}--\r\n").as_bytes())?;
    Ok((format!("multipart/form-data; boundary={boundary}"), body))
}

/// Search filters use resolved Discord IDs; name and date resolution belongs to the caller.
#[derive(Debug, Default, Clone)]
pub struct SearchQuery {
    pub content: Option<String>,
    pub author_ids: Vec<u64>,
    pub channel_ids: Vec<u64>,
    pub has: Vec<String>,
    pub min_id: Option<u64>,
    pub max_id: Option<u64>,
    pub offset: u32,
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchResultsPage {
    pub total_results: u64,
    pub messages: Vec<Vec<SearchMessage>>,
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchMessage {
    #[serde(flatten)]
    pub message: pc_model::Message,
    #[serde(default)]
    pub hit: bool,
}

/// One archived thread and its server-provided archive timestamp, if present.
#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThread {
    #[serde(flatten)]
    pub channel: pc_model::Channel,
    #[serde(default)]
    pub thread_metadata: Option<ArchivedThreadMetadata>,
}

#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThreadMetadata {
    #[serde(default)]
    pub archived: Option<bool>,
    #[serde(default)]
    pub archive_timestamp: Option<String>,
}

/// A single server page; `has_more` means potentially more, not completeness.
#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThreadsPage {
    pub threads: Vec<ArchivedThread>,
    pub has_more: bool,
}

fn encode_query(value: &str) -> String {
    value
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

fn validate_target(own_id: u64, user_id: u64) -> Result<(), Error> {
    if own_id == 0 || user_id == 0 || own_id == user_id {
        return Err(Error::InvalidUserId);
    }
    Ok(())
}

// Exactly one cursor can be represented in a channel message request.
enum MessageCursor {
    Before(u64),
    Around(u64),
}

pub struct HttpClient {
    transport: Arc<dyn Http>,
    token: String,
    rates: Mutex<Rates>,
    cancelled: tokio::sync::watch::Sender<bool>,
}
impl HttpClient {
    pub fn new(transport: Arc<dyn Http>, token: String) -> Self {
        Self {
            transport,
            token,
            rates: Mutex::new(Rates::default()),
            cancelled: tokio::sync::watch::channel(false).0,
        }
    }
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
    pub async fn logout(&self) {
        let _ = tokio::time::timeout(
            Duration::from_secs(5),
            self.transport.send(HttpRequest {
                method: "POST".into(),
                url: "https://discord.com/api/v9/auth/logout".into(),
                headers: vec![
                    HttpHeader {
                        name: "Authorization".into(),
                        value: self.token.clone(),
                    },
                    HttpHeader {
                        name: "Content-Type".into(),
                        value: "application/json".into(),
                    },
                ],
                body: Some(b"{}".to_vec()),
                timeout_ms: Some(5000),
            }),
        )
        .await;
    }
    pub async fn current_user(&self) -> Result<pc_model::User, Error> {
        self.request("GET", "/users/@me".into(), None).await
    }
    pub async fn user_settings(&self) -> Result<serde_json::Value, Error> {
        self.request("GET", "/users/@me/settings-proto/1".into(), None)
            .await
    }
    /// Modify only the supplied fields of one channel override. Returns the updated guild settings JSON.
    pub async fn update_channel_notifications(
        &self,
        guild: u64,
        channel: u64,
        message_notifications: Option<pc_account::NotificationLevel>,
        muted: Option<bool>,
    ) -> Result<serde_json::Value, Error> {
        let mut fields = serde_json::Map::new();
        if let Some(level) = message_notifications {
            fields.insert("message_notifications".into(), level.raw().into());
        }
        if let Some(value) = muted {
            fields.insert("muted".into(), value.into());
        }
        let body = serde_json::json!({"channel_overrides": {channel.to_string(): fields}});
        self.request(
            "PATCH",
            format!("/users/@me/guilds/{guild}/settings"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    pub async fn private_channels(&self) -> Result<Vec<pc_model::Channel>, Error> {
        self.request("GET", "/users/@me/channels".into(), None)
            .await
    }
    /// Send a request to one user. An existing incoming request may be accepted by Discord.
    pub async fn send_friend_request(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, b"{}").await
    }
    /// Accept one incoming request. The caller must establish that it is incoming;
    /// the server route also creates a request if none exists.
    pub async fn accept_friend_request(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, b"{}").await
    }
    /// Remove a friend, cancel or reject a request, or unblock one user.
    pub async fn remove_relationship(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "DELETE",
            format!("/users/@me/relationships/{user_id}"),
            None,
        )
        .await
    }
    /// Block one user.
    pub async fn block_user(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, br#"{"type":2}"#)
            .await
    }
    async fn put_relationship(&self, own_id: u64, user_id: u64, body: &[u8]) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "PUT",
            format!("/users/@me/relationships/{user_id}"),
            Some(body.to_vec()),
        )
        .await
    }
    /// Create or open one DM; no message is sent. Returns the server channel.
    pub async fn open_dm(&self, own_id: u64, user_id: u64) -> Result<pc_model::Channel, Error> {
        validate_target(own_id, user_id)?;
        let channel: pc_model::Channel = self
            .request(
                "POST",
                "/users/@me/channels".into(),
                Some(
                    serde_json::json!({"recipients": [user_id.to_string()]})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        if channel.id.0 == 0 || channel.kind != pc_model::ChannelType::Dm {
            return Err(Error::InvalidResponse);
        }
        Ok(channel)
    }
    pub async fn guild_channels(&self, id: u64) -> Result<Vec<pc_model::Channel>, Error> {
        self.request("GET", format!("/guilds/{id}/channels"), None)
            .await
    }
    /// Active threads visible to the current account in one parent channel.
    pub async fn active_threads(
        &self,
        guild: u64,
        parent: u64,
    ) -> Result<Vec<pc_model::Channel>, Error> {
        #[derive(serde::Deserialize)]
        struct Response {
            threads: Vec<pc_model::Channel>,
        }
        let response: Response = self
            .request("GET", format!("/guilds/{guild}/threads/active"), None)
            .await?;
        Ok(response
            .threads
            .into_iter()
            .filter(|thread| thread.parent_id.map(|id| id.0) == Some(parent))
            .collect())
    }
    /// Fetch one public archived page. `before` is an ISO8601 archive timestamp.
    pub async fn public_archived_threads(
        &self,
        parent: u64,
        before: Option<&str>,
        limit: u32,
    ) -> Result<ArchivedThreadsPage, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        let mut path = format!("/channels/{parent}/threads/archived/public?limit={limit}");
        if let Some(timestamp) = before {
            path.push_str(&format!("&before={}", encode_query(timestamp)));
        }
        self.request("GET", path, None).await
    }

    /// Fetch one joined-private archived page. `before` is a thread snowflake.
    pub async fn joined_private_archived_threads(
        &self,
        parent: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<ArchivedThreadsPage, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        let mut path =
            format!("/channels/{parent}/users/@me/threads/archived/private?limit={limit}");
        if let Some(id) = before {
            path.push_str(&format!("&before={id}"));
        }
        self.request("GET", path, None).await
    }
    pub async fn messages(
        &self,
        channel: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        self.message_page(channel, before.map(MessageCursor::Before), limit)
            .await
    }
    /// Fetch one bounded page around a message, sorted by ascending snowflake.
    /// The requested limit is clamped to Discord's supported range of 1–100.
    pub async fn messages_around(
        &self,
        channel: u64,
        around: u64,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        self.message_page(
            channel,
            Some(MessageCursor::Around(around)),
            limit.clamp(1, 100),
        )
        .await
    }
    async fn message_page(
        &self,
        channel: u64,
        cursor: Option<MessageCursor>,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        let mut path = format!("/channels/{channel}/messages?limit={limit}");
        match cursor {
            Some(MessageCursor::Before(id)) => path.push_str(&format!("&before={id}")),
            Some(MessageCursor::Around(id)) => path.push_str(&format!("&around={id}")),
            None => {}
        }
        let mut messages: Vec<pc_model::Message> = self.request("GET", path, None).await?;
        messages.sort_by_key(|m| m.id.0);
        Ok(messages)
    }
    /// Fetch one 25-result search page. Retry indexing at most three times, with
    /// a maximum individual wait of ten seconds; cancellation interrupts waits.
    pub async fn search_guild(
        &self,
        guild: u64,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        self.search(format!("/guilds/{guild}/messages/search"), query)
            .await
    }
    pub async fn search_channel(
        &self,
        channel: u64,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        self.search(format!("/channels/{channel}/messages/search"), query)
            .await
    }
    async fn search(
        &self,
        mut path: String,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        if query.offset > 9975 {
            return Err(Error::InvalidSearchOffset);
        }
        path.push_str(&format!("?limit=25&offset={}", query.offset));
        if let Some(content) = &query.content {
            path.push_str(&format!("&content={}", encode_query(content)));
        }
        for id in &query.author_ids {
            path.push_str(&format!("&author_id={id}"));
        }
        for id in &query.channel_ids {
            path.push_str(&format!("&channel_id={id}"));
        }
        for value in &query.has {
            path.push_str(&format!("&has={}", encode_query(value)));
        }
        if let Some(id) = query.min_id {
            path.push_str(&format!("&min_id={id}"));
        }
        if let Some(id) = query.max_id {
            path.push_str(&format!("&max_id={id}"));
        }
        let mut cancelled = self.cancelled.subscribe();
        for attempt in 0..=3 {
            match self.request("GET", path.clone(), None).await {
                Err(Error::SearchIndexing { retry_after_ms })
                    if attempt < 3 && retry_after_ms <= 10_000 =>
                {
                    tokio::select! {
                        biased;
                        _ = cancelled.wait_for(|value| *value) => return Err(Error::Cancelled),
                        _ = tokio::time::sleep(Duration::from_millis(retry_after_ms.max(100))) => {}
                    }
                }
                result => return result,
            }
        }
        unreachable!()
    }
    pub async fn pins(&self, channel: u64) -> Result<Vec<pc_model::Message>, Error> {
        #[derive(serde::Deserialize)]
        struct Pin {
            pinned_at: String,
            message: pc_model::Message,
        }
        #[derive(serde::Deserialize)]
        struct Page {
            items: Vec<Pin>,
            has_more: bool,
        }
        let mut result = Vec::new();
        let mut before: Option<String> = None;
        loop {
            let mut path = format!("/channels/{channel}/messages/pins?limit=50");
            if let Some(ref timestamp) = before {
                let encoded: String = timestamp
                    .bytes()
                    .map(|b| {
                        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                            (b as char).to_string()
                        } else {
                            format!("%{b:02X}")
                        }
                    })
                    .collect();
                path.push_str(&format!("&before={encoded}"));
            }
            let page: Page = self.request("GET", path, None).await?;
            let next = page.items.last().map(|pin| pin.pinned_at.clone());
            result.extend(page.items.into_iter().map(|pin| pin.message));
            if !page.has_more {
                break;
            }
            if next.is_none() || next == before {
                return Err(Error::InvalidResponse);
            }
            before = next;
        }
        Ok(result)
    }
    pub async fn send_message(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
    ) -> Result<pc_model::Message, Error> {
        let mut body = serde_json::json!({"content":content,"nonce":nonce,"enforce_nonce":true});
        if let Some(id) = reply_to {
            body["message_reference"] = serde_json::json!({"message_id":id.to_string()});
        }
        self.request(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    /// Send already-loaded attachments with the same nonce and reply semantics as `send_message`.
    pub async fn send_message_with_attachments(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadAttachment>,
    ) -> Result<pc_model::Message, Error> {
        if *self.cancelled.borrow() {
            return Err(Error::Cancelled);
        }
        let (content_type, body) = multipart_body(content, nonce, reply_to, &files)?;
        self.request_with_content_type(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body),
            &content_type,
        )
        .await
    }
    pub async fn edit_message(
        &self,
        channel: u64,
        message: u64,
        content: String,
    ) -> Result<pc_model::Message, Error> {
        self.request(
            "PATCH",
            format!("/channels/{channel}/messages/{message}"),
            Some(
                serde_json::json!({"content": content})
                    .to_string()
                    .into_bytes(),
            ),
        )
        .await
    }
    /// Acknowledge a channel message for the authenticated user.
    ///
    /// This only sends the request; callers must coordinate local read state and
    /// avoid using it to move the acknowledgement backwards.
    pub async fn acknowledge_message(&self, channel: u64, message: u64) -> Result<(), Error> {
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/messages/{message}/ack"),
                Some(serde_json::json!({"token": null}).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
    pub async fn delete_message(&self, channel: u64, message: u64) -> Result<(), Error> {
        self.request(
            "DELETE",
            format!("/channels/{channel}/messages/{message}"),
            None,
        )
        .await
    }
    /// Set the authenticated user's normal reaction; emoji is raw Unicode or name:id.
    pub async fn set_reaction(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        add: bool,
    ) -> Result<(), Error> {
        let encoded: String = emoji
            .bytes()
            .map(|b| {
                if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                    (b as char).to_string()
                } else {
                    format!("%{b:02X}")
                }
            })
            .collect();
        self.request(
            if add { "PUT" } else { "DELETE" },
            format!("/channels/{channel}/messages/{message}/reactions/{encoded}/@me"),
            None,
        )
        .await
    }
    /// `POST /attachments/refresh-urls`: re-signs expired attachment URLs, at most 50 per
    /// request. Returns `(original, refreshed)` pairs in server order.
    pub async fn refresh_attachment_urls(
        &self,
        urls: &[String],
    ) -> Result<Vec<(String, String)>, Error> {
        #[derive(serde::Deserialize)]
        struct Pair {
            original: String,
            refreshed: String,
        }
        #[derive(serde::Deserialize)]
        struct Response {
            #[serde(default)]
            refreshed_urls: Vec<Pair>,
        }
        let mut result = Vec::with_capacity(urls.len());
        for chunk in urls.chunks(50) {
            let body = serde_json::json!({ "attachment_urls": chunk });
            let response: Response = self
                .request(
                    "POST",
                    "/attachments/refresh-urls".into(),
                    Some(body.to_string().into_bytes()),
                )
                .await?;
            result.extend(
                response
                    .refreshed_urls
                    .into_iter()
                    .map(|p| (p.original, p.refreshed)),
            );
        }
        Ok(result)
    }
    async fn request<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
    ) -> Result<T, Error> {
        self.request_with_content_type(method, path, body, "application/json")
            .await
    }
    async fn request_with_content_type<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(method, path, body, content_type, true)
            .await
    }
    async fn request_once<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(method, path, body, "application/json", false)
            .await
    }
    async fn request_with_retry_policy<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
        retry_rate_limit: bool,
    ) -> Result<T, Error> {
        let mut cancelled = self.cancelled.subscribe();
        if *cancelled.borrow() {
            return Err(Error::Cancelled);
        }
        tokio::select! {
            biased;
            _ = cancelled.wait_for(|cancelled| *cancelled) => Err(Error::Cancelled),
            result = self.request_active(method,path,body,content_type,retry_rate_limit) => result,
        }
    }
    async fn request_active<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
        retry_rate_limit: bool,
    ) -> Result<T, Error> {
        let route = route_key(method, &path);
        let major = major_resource(&path);
        let route_gate = self.rates.lock().await.gate(&route)?;
        for attempt in 0..=3 {
            // Only requests for the same route queue behind one another.
            let _gate = loop {
                let gate = route_gate.lock().await;
                let mut rates = self.rates.lock().await;
                rates.check_invalid()?;
                let deadline = rates.deadline(&route);
                let global = rates.global.is_some_and(|time| time > Instant::now());
                drop(rates);
                match deadline.filter(|t| *t > Instant::now()) {
                    Some(deadline) => {
                        let delay = deadline.saturating_duration_since(Instant::now());
                        if delay > Duration::from_secs(10) {
                            return Err(rate_error(delay, global));
                        }
                        drop(gate);
                        tokio::time::sleep_until(deadline).await;
                    }
                    None => break gate,
                }
            };
            let req = HttpRequest {
                method: method.into(),
                url: format!("https://discord.com/api/v9{path}"),
                headers: vec![
                    HttpHeader {
                        name: "Authorization".into(),
                        value: self.token.clone(),
                    },
                    HttpHeader {
                        name: "Content-Type".into(),
                        value: content_type.into(),
                    },
                    HttpHeader {
                        name: "User-Agent".into(),
                        value: "PaneCord (https://github.com/MateuszJuszczyk/PaneCord, 0.1)".into(),
                    },
                ],
                body: body.clone(),
                timeout_ms: Some(30_000),
            };
            let response = self
                .transport
                .send(req)
                .await
                .map_err(|_| Error::Transport)?;
            self.rates.lock().await.observe(&route, &major, &response);
            if response.status == 429 && attempt < 3 && retry_rate_limit {
                let delay = retry_delay(&response).unwrap_or(Duration::from_secs(1));
                if delay <= Duration::from_secs(10) {
                    continue;
                }
            }
            if response.status == 202
                && path
                    .split('?')
                    .next()
                    .unwrap_or(&path)
                    .ends_with("/messages/search")
            {
                let delay = retry_delay(&response).unwrap_or(Duration::from_secs(1));
                return Err(Error::SearchIndexing {
                    retry_after_ms: delay.as_millis().min(u128::from(u64::MAX)) as u64,
                });
            }
            if !(200..300).contains(&response.status) {
                let v: serde_json::Value =
                    serde_json::from_slice(&response.body).unwrap_or_default();
                let code = v.get("code").and_then(serde_json::Value::as_i64);
                let message = v
                    .get("message")
                    .and_then(serde_json::Value::as_str)
                    .unwrap_or("Request rejected")
                    .replace(&self.token, "<redacted>")
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(512)
                    .collect();
                return Err(match response.status {
                    401 => Error::AuthInvalid {
                        status: response.status,
                        code,
                        message,
                    },
                    429 => Error::RateLimited {
                        status: response.status,
                        code,
                        message,
                        retry_after_ms: retry_delay(&response)
                            .unwrap_or(Duration::from_secs(1))
                            .as_millis() as u64,
                        global: serde_json::from_slice::<serde_json::Value>(&response.body)
                            .ok()
                            .and_then(|v| v.get("global").and_then(serde_json::Value::as_bool))
                            == Some(true)
                            || header(&response, "x-ratelimit-global") == Some("true")
                            || header(&response, "x-ratelimit-scope") == Some("global"),
                    },
                    status => Error::Http {
                        status,
                        code,
                        message,
                    },
                });
            }
            return serde_json::from_slice(if response.body.is_empty() {
                b"null"
            } else {
                &response.body
            })
            .map_err(|_| Error::InvalidResponse);
        }
        unreachable!()
    }
}
fn rate_error(delay: Duration, global: bool) -> Error {
    Error::RateLimited {
        status: 429,
        code: None,
        message: "Rate limit cooldown".into(),
        retry_after_ms: delay.as_millis().min(u128::from(u64::MAX)) as u64,
        global,
    }
}
#[derive(Default)]
struct Rates {
    gates: HashMap<String, (Arc<Mutex<()>>, Instant)>,
    invalid: VecDeque<Instant>,
    next_cleanup: Option<Instant>,
    global: Option<Instant>,
    buckets: HashMap<String, String>,
    deadlines: HashMap<String, Instant>,
}
const RETENTION: Duration = Duration::from_secs(600);
const MAX_ROUTES: usize = 1024;
const INVALID_LIMIT: usize = 100;

// Normalize only numeric message IDs. Literal children (search, pins), methods,
// major resources and every other path component remain distinct.
fn route_key(method: &str, path: &str) -> String {
    let mut parts: Vec<_> = path.split('?').next().unwrap_or(path).split('/').collect();
    for i in 1..parts.len() {
        if parts[i - 1] == "messages"
            && !parts[i].is_empty()
            && parts[i].bytes().all(|b| b.is_ascii_digit())
        {
            parts[i] = ":message_id";
        }
    }
    format!("{method} {}", parts.join("/"))
}

fn major_resource(path: &str) -> String {
    let parts: Vec<_> = path.split('?').next().unwrap_or(path).split('/').collect();
    if let Some(pair) = parts
        .windows(2)
        .find(|pair| matches!(pair[0], "channels" | "guilds"))
    {
        return format!("/{}/{}", pair[0], pair[1]);
    }
    parts.into_iter().take(3).collect::<Vec<_>>().join("/")
}

impl Rates {
    fn check_invalid(&mut self) -> Result<(), Error> {
        let now = Instant::now();
        while self
            .invalid
            .front()
            .is_some_and(|time| *time + RETENTION <= now)
        {
            self.invalid.pop_front();
        }
        if self.invalid.len() >= INVALID_LIMIT {
            return Err(rate_error(self.invalid[0] + RETENTION - now, true));
        }
        Ok(())
    }

    fn gate(&mut self, route: &str) -> Result<Arc<Mutex<()>>, Error> {
        self.check_invalid()?;
        let now = Instant::now();
        self.deadlines.retain(|_, time| *time > now);
        let at_capacity = self.gates.len() >= MAX_ROUTES;
        // An Arc is held for the entire request, including waits/retries. Never
        // remove its registry entry while any caller could still use that gate.
        let cleanup = at_capacity || self.next_cleanup.is_none_or(|time| time <= now);
        if cleanup {
            self.next_cleanup = Some(now + Duration::from_secs(60));
            let remove: Vec<_> = self
                .gates
                .iter()
                .filter(|(key, (gate, used))| {
                    Arc::strong_count(gate) == 1
                        && (at_capacity || *used + RETENTION <= now)
                        && self.deadline(key).is_none_or(|until| until <= now)
                })
                .map(|(key, _)| key.clone())
                .collect();
            for key in remove {
                self.gates.remove(&key);
                self.buckets.remove(&key);
            }
        }
        if !self.gates.contains_key(route) && self.gates.len() >= MAX_ROUTES {
            return Err(rate_error(RETENTION, false));
        }
        let (gate, used) = self
            .gates
            .entry(route.to_owned())
            .or_insert_with(|| (Arc::new(Mutex::new(())), now));
        *used = now;
        Ok(gate.clone())
    }
    fn deadline(&self, route: &str) -> Option<Instant> {
        let key = self.buckets.get(route).map(String::as_str).unwrap_or(route);
        self.global
            .into_iter()
            .chain(self.deadlines.get(key).copied())
            .max()
    }
    fn observe(&mut self, route: &str, major: &str, response: &HttpResponse) {
        let now = Instant::now();
        self.deadlines.retain(|_, time| *time > now);
        if matches!(response.status, 401 | 403 | 429)
            && !(response.status == 429 && header(response, "x-ratelimit-scope") == Some("shared"))
        {
            // Calls already in flight can finish after the breaker trips.
            // Keeping the latest 100 timestamps conservatively extends the pause.
            if self.invalid.len() == INVALID_LIMIT {
                self.invalid.pop_front();
            }
            self.invalid.push_back(now);
        }
        if let Some((_, used)) = self.gates.get_mut(route) {
            *used = now;
        }
        let previous_deadline = self.deadline(route);
        if let Some(bucket) = header(response, "x-ratelimit-bucket") {
            self.buckets
                .insert(route.to_owned(), format!("{bucket}:{major}"));
        }
        // A remapped bucket must not shorten a previously learned cooldown.
        if let Some(until) = previous_deadline.filter(|time| *time > now) {
            let key = self.buckets.get(route).map(String::as_str).unwrap_or(route);
            if self.deadlines.contains_key(key) || self.deadlines.len() < MAX_ROUTES {
                self.deadlines
                    .entry(key.to_owned())
                    .and_modify(|old| *old = (*old).max(until))
                    .or_insert(until);
            } else {
                self.global = Some(self.global.map_or(until, |old| old.max(until)));
            }
        }
        let json: serde_json::Value = serde_json::from_slice(&response.body).unwrap_or_default();
        let global = json.get("global").and_then(serde_json::Value::as_bool) == Some(true)
            || header(response, "x-ratelimit-global") == Some("true")
            || header(response, "x-ratelimit-scope") == Some("global");
        if response.status == 429 || header(response, "x-ratelimit-remaining") == Some("0") {
            let delay = retry_delay(response).unwrap_or(Duration::from_secs(1));
            let until = now + delay.max(Duration::from_millis(1));
            if global {
                self.global = Some(self.global.map_or(until, |old| old.max(until)));
            } else {
                let key = self
                    .buckets
                    .get(route)
                    .cloned()
                    .unwrap_or_else(|| route.to_owned());
                // Bucket IDs can change even for one route. If their live
                // cooldowns fill the budget, conservatively pause all routes.
                if !self.deadlines.contains_key(&key) && self.deadlines.len() >= MAX_ROUTES {
                    self.global = Some(self.global.map_or(until, |old| old.max(until)));
                    return;
                }
                self.deadlines
                    .entry(key)
                    .and_modify(|old| *old = (*old).max(until))
                    .or_insert(until);
            }
        }
    }
}
fn header<'a>(r: &'a HttpResponse, name: &str) -> Option<&'a str> {
    r.headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}
fn retry_delay(r: &HttpResponse) -> Option<Duration> {
    let json: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
    let secs = json
        .get("retry_after")
        .and_then(serde_json::Value::as_f64)
        .or_else(|| header(r, "retry-after").and_then(|s| s.parse().ok()))
        .or_else(|| header(r, "x-ratelimit-reset-after").and_then(|s| s.parse().ok()))?;
    if secs.is_finite() && (0.0..=86400.0).contains(&secs) {
        Some(Duration::from_secs_f64(secs))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::TransportError;
    use serde_json::json;
    use std::{collections::VecDeque, sync::Mutex as StdMutex};
    pub(super) struct Fake {
        responses: StdMutex<VecDeque<Result<HttpResponse, TransportError>>>,
        pub(super) requests: StdMutex<Vec<(Instant, HttpRequest)>>,
    }
    #[async_trait::async_trait]
    impl Http for Fake {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests
                .lock()
                .unwrap()
                .push((Instant::now(), request));
            self.responses
                .lock()
                .unwrap()
                .pop_front()
                .expect("unexpected retry")
        }
    }
    pub(super) fn response(
        status: u16,
        body: serde_json::Value,
        headers: &[(&str, &str)],
    ) -> Result<HttpResponse, TransportError> {
        Ok(HttpResponse {
            status,
            body: serde_json::to_vec(&body).unwrap(),
            headers: headers
                .iter()
                .map(|(k, v)| HttpHeader {
                    name: (*k).into(),
                    value: (*v).into(),
                })
                .collect(),
        })
    }
    pub(super) fn client(
        responses: Vec<Result<HttpResponse, TransportError>>,
    ) -> (HttpClient, Arc<Fake>) {
        let fake = Arc::new(Fake {
            responses: StdMutex::new(responses.into()),
            requests: StdMutex::new(vec![]),
        });
        (HttpClient::new(fake.clone(), "secret-token".into()), fake)
    }
    #[tokio::test]
    async fn relationship_actions_and_dm_use_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(200, json!({"id":"9","type":1}), &[]),
        ]);
        client.send_friend_request(1, 2).await.unwrap();
        client.accept_friend_request(1, 2).await.unwrap();
        client.remove_relationship(1, 2).await.unwrap();
        client.block_user(1, 2).await.unwrap();
        assert_eq!(client.open_dm(1, 2).await.unwrap().id.0, 9);
        let requests = fake.requests.lock().unwrap();
        for (i, (method, path, body)) in [
            ("PUT", "/users/@me/relationships/2", Some(json!({}))),
            ("PUT", "/users/@me/relationships/2", Some(json!({}))),
            ("DELETE", "/users/@me/relationships/2", None),
            ("PUT", "/users/@me/relationships/2", Some(json!({"type":2}))),
            (
                "POST",
                "/users/@me/channels",
                Some(json!({"recipients":["2"]})),
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[i].1;
            assert_eq!(request.method, method);
            assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
            assert_eq!(
                request
                    .body
                    .as_ref()
                    .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                body
            );
        }
    }
    #[tokio::test]
    async fn relationship_validation_errors_and_ambiguous_writes() {
        let (client, fake) = client(vec![
            response(403, json!({"code": 42, "message":"denied"}), &[]),
            Err(TransportError::Timeout),
            response(200, json!({"id":"9","type":3}), &[]),
            response(200, json!({"id":"9"}), &[]),
        ]);
        for (own, target) in [(0, 2), (1, 0), (1, 1)] {
            assert!(matches!(
                client.send_friend_request(own, target).await,
                Err(Error::InvalidUserId)
            ));
            assert!(matches!(
                client.open_dm(own, target).await,
                Err(Error::InvalidUserId)
            ));
        }
        assert!(matches!(
            client.block_user(1, 2).await,
            Err(Error::Http {
                status: 403,
                code: Some(42),
                ..
            })
        ));
        assert!(matches!(
            client.remove_relationship(1, 2).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
        assert!(matches!(
            client.open_dm(1, 2).await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.open_dm(1, 2).await,
            Err(Error::InvalidResponse)
        ));
        client.cancel();
        assert!(matches!(
            client.accept_friend_request(1, 2).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 4);
    }
    #[tokio::test]
    async fn search_distinguishes_hits_from_context() {
        let message = |id: &str, hit: Option<bool>| {
            let mut value = json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
            if let Some(hit) = hit {
                value["hit"] = json!(hit);
            }
            value
        };
        let (client, _) = client(vec![response(
            200,
            json!({"total_results":1,"messages":[[message("1",None),message("2",Some(true)),message("3",Some(false))]]}),
            &[],
        )]);
        let page = client
            .search_guild(9, &SearchQuery::default())
            .await
            .unwrap();
        assert_eq!(page.messages[0].iter().filter(|m| m.hit).count(), 1);
        assert_eq!(page.messages[0][1].message.id.0, 2);
    }

    #[tokio::test]
    async fn search_encodes_filters_and_preserves_pagination() {
        let (client, fake) = client(vec![response(
            200,
            json!({"total_results": 42, "messages": []}),
            &[],
        )]);
        let query = SearchQuery {
            content: Some("hello & ż".into()),
            author_ids: vec![1, 2],
            channel_ids: vec![3],
            has: vec!["image".into()],
            min_id: Some(4),
            max_id: Some(5),
            offset: 25,
        };
        let page = client.search_guild(9, &query).await.unwrap();
        assert_eq!(page.total_results, 42);
        assert!(page.messages.is_empty());
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/guilds/9/messages/search?limit=25&offset=25&content=hello%20%26%20%C5%BC&author_id=1&author_id=2&channel_id=3&has=image&min_id=4&max_id=5"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn search_retries_indexing_and_channel_errors_propagate() {
        let (client, fake) = client(vec![
            response(202, json!({"retry_after": 0}), &[]),
            response(200, json!({"total_results": 0, "messages": []}), &[]),
            response(403, json!({"message":"Forbidden"}), &[]),
        ]);
        client
            .search_channel(7, &SearchQuery::default())
            .await
            .unwrap();
        assert!(matches!(
            client.search_channel(7, &SearchQuery::default()).await,
            Err(Error::Http { status: 403, .. })
        ));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert!(requests[0].1.url.contains("/channels/7/messages/search"));
        assert!(requests[1].0.duration_since(requests[0].0) >= Duration::from_millis(100));
    }

    #[tokio::test(start_paused = true)]
    async fn search_indexing_is_bounded_and_cancelled() {
        let (first_client, _) = client(vec![response(202, json!({"retry_after": 30}), &[])]);
        assert!(matches!(
            first_client.search_guild(1, &SearchQuery::default()).await,
            Err(Error::SearchIndexing {
                retry_after_ms: 30000
            })
        ));
        let (client, _) = client(vec![response(202, json!({"retry_after": 5}), &[])]);
        let task = async {
            tokio::task::yield_now().await;
            client.cancel();
        };
        let query = SearchQuery::default();
        let (result, ()) = tokio::join!(client.search_guild(1, &query), task);
        assert!(matches!(result, Err(Error::Cancelled)));
        assert!(matches!(
            client
                .search_guild(
                    1,
                    &SearchQuery {
                        offset: 9976,
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidSearchOffset)
        ));
    }

    #[tokio::test]
    async fn channel_notification_patch_is_partial_and_authenticated() {
        let result = json!({"guild_id":"5","channel_overrides":[{"channel_id":"9","muted":true}]});
        let (client, fake) = client(vec![response(200, result.clone(), &[])]);
        assert_eq!(
            client
                .update_channel_notifications(
                    5,
                    9,
                    Some(pc_account::NotificationLevel::Mentions),
                    Some(true)
                )
                .await
                .unwrap(),
            result
        );
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "PATCH");
        assert_eq!(
            req.url,
            "https://discord.com/api/v9/users/@me/guilds/5/settings"
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"channel_overrides":{"9":{"message_notifications":1,"muted":true}}})
        );
    }
    #[tokio::test(start_paused = true)]
    async fn rate_limit_is_retried_after_deadline() {
        let (client, fake) = client(vec![
            response(429, json!({"retry_after":2.0,"global":true}), &[]),
            response(200, json!({"id":"1"}), &[]),
        ]);
        client.current_user().await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[1].0.duration_since(requests[0].0) >= Duration::from_secs(2));
    }
    #[tokio::test]
    async fn long_rate_limit_returns_without_waiting() {
        let (client, fake) = client(vec![response(
            429,
            json!({"retry_after":3600,"global":true}),
            &[],
        )]);
        let error = client.current_user().await.unwrap_err();
        assert!(matches!(
            error,
            Error::RateLimited {
                retry_after_ms: 3_600_000,
                global: true,
                ..
            }
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn post_transport_failure_is_never_retried() {
        let (client, fake) = client(vec![Err(TransportError::Timeout)]);
        assert!(matches!(
            client
                .send_message(1, "hi".into(), "123".into(), None)
                .await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn unauthorized_is_distinct_from_missing_permissions_and_redacts_token() {
        let (client, _) = client(vec![
            response(401, json!({"code":40001,"message":"bad secret-token"}), &[]),
            response(
                403,
                json!({"code":50013,"message":"Missing Permissions"}),
                &[],
            ),
        ]);
        let error = client.current_user().await.unwrap_err();
        assert!(matches!(error, Error::AuthInvalid { .. }));
        assert!(!error.to_string().contains("secret-token"));
        assert!(matches!(
            client.current_user().await,
            Err(Error::Http { status: 403, .. })
        ));
    }
    #[tokio::test]
    async fn active_threads_are_filtered_by_parent() {
        let (client, fake) = client(vec![response(
            200,
            json!({"threads":[
            {"id":"1","type":11,"parent_id":"10","name":"First"},
            {"id":"2","type":11,"parent_id":"11","name":"Other"}
        ],"members":[]}),
            &[],
        )]);
        let threads = client.active_threads(5, 10).await.unwrap();
        assert_eq!(threads.len(), 1);
        assert_eq!(threads[0].id.0, 1);
        assert!(
            fake.requests.lock().unwrap()[0]
                .1
                .url
                .ends_with("/guilds/5/threads/active")
        );
    }
    #[tokio::test]
    async fn archived_pages_preserve_cursors_and_use_authenticated_routes() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"threads":[{"id":"22","type":11,"parent_id":"10","thread_metadata":{"archive_timestamp":"2026-01-02T10:00:00+00:00"}}],"members":[],"has_more":true}),
                &[],
            ),
            response(
                200,
                json!({"threads":[{"id":"21","type":12,"parent_id":"10"}],"members":[],"has_more":false}),
                &[],
            ),
        ]);
        let public = client
            .public_archived_threads(10, Some("2026-01-02T10:00:00+00:00"), 50)
            .await
            .unwrap();
        assert!(public.has_more);
        assert_eq!(public.threads[0].channel.id.0, 22);
        assert_eq!(
            public.threads[0]
                .thread_metadata
                .as_ref()
                .unwrap()
                .archive_timestamp
                .as_deref(),
            Some("2026-01-02T10:00:00+00:00")
        );
        let private = client
            .joined_private_archived_threads(10, Some(22), 1)
            .await
            .unwrap();
        assert!(!private.has_more);
        assert_eq!(private.threads[0].channel.id.0, 21);
        assert!(private.threads[0].thread_metadata.is_none());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/threads/archived/public?limit=50&before=2026-01-02T10%3A00%3A00%2B00%3A00"
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/channels/10/users/@me/threads/archived/private?limit=1&before=22"
        );
        for (_, request) in requests.iter() {
            assert_eq!(request.method, "GET");
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
    }
    #[tokio::test]
    async fn archived_pages_validate_and_propagate_errors_and_cancellation() {
        let (client, fake) = client(vec![
            response(403, json!({"message":"Forbidden"}), &[]),
            response(200, json!({"threads":[],"members":[]}), &[]),
            Err(TransportError::Timeout),
        ]);
        assert!(matches!(
            client.public_archived_threads(1, None, 0).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 101).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.public_archived_threads(1, None, 1).await,
            Err(Error::Http { status: 403, .. })
        ));
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 1).await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.public_archived_threads(1, None, 1).await,
            Err(Error::Transport)
        ));
        client.cancel();
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 1).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 3);
    }
    #[tokio::test]
    async fn pins_follow_cursor_and_project_messages_in_pin_order() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![
            response(
                200,
                json!({"items":[{"pinned_at":"2026-01-02T10:00:00+00:00","message":message("4")}],"has_more":true}),
                &[],
            ),
            response(
                200,
                json!({"items":[{"pinned_at":"2026-01-01T00:00:00Z","message":message("3")}],"has_more":false}),
                &[],
            ),
        ]);
        let pins = client.pins(10).await.unwrap();
        assert_eq!(pins.iter().map(|m| m.id.0).collect::<Vec<_>>(), vec![4, 3]);
        let requests = fake.requests.lock().unwrap();
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/channels/10/messages/pins?limit=50")
        );
        assert!(
            requests[1]
                .1
                .url
                .ends_with("&before=2026-01-02T10%3A00%3A00%2B00%3A00")
        );
        assert!(
            requests[0]
                .1
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
    }
    #[tokio::test]
    async fn own_reactions_encode_one_path_segment_and_accept_204() {
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![Ok(empty.clone()), Ok(empty)]);
        client
            .set_reaction(10, 12, "👍".into(), true)
            .await
            .unwrap();
        client
            .set_reaction(10, 12, "blob:123".into(), false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert!(requests[0].1.url.ends_with("/reactions/%F0%9F%91%8D/@me"));
        assert!(requests[1].1.url.ends_with("/reactions/blob%3A123/@me"));
        for (_, req) in requests.iter() {
            assert!(
                req.headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
    }
    #[tokio::test]
    async fn edit_and_delete_use_authenticated_message_routes() {
        let message = json!({"id":"12","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"changed"});
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![response(200, message, &[]), Ok(empty)]);
        client.edit_message(10, 12, "changed".into()).await.unwrap();
        client.delete_message(10, 12).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        for (_, req) in requests.iter() {
            assert_eq!(
                req.url,
                "https://discord.com/api/v9/channels/10/messages/12"
            );
            assert!(
                req.headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
        assert_eq!(requests[0].1.method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"content":"changed"})
        );
        assert_eq!(requests[1].1.method, "DELETE");
        assert!(requests[1].1.body.is_none());
    }
    #[tokio::test]
    async fn acknowledgement_uses_authenticated_route_and_payload() {
        let (client, fake) = client(vec![response(200, json!({"token": null}), &[])]);
        client.acknowledge_message(10, 12).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "POST");
        assert_eq!(
            req.url,
            "https://discord.com/api/v9/channels/10/messages/12/ack"
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Content-Type" && h.value == "application/json")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"token": null})
        );
    }
    #[tokio::test]
    async fn acknowledgement_propagates_errors_without_retrying_transport() {
        let (client, fake) = client(vec![
            response(401, json!({"code": 42, "message": "bad secret-token"}), &[]),
            response(403, json!({"code": 50013, "message": "Forbidden"}), &[]),
            Err(TransportError::Timeout),
            response(200, json!("valid response"), &[]),
        ]);
        assert!(
            matches!(client.acknowledge_message(1, 2).await, Err(Error::AuthInvalid { code: Some(42), message, .. }) if !message.contains("secret-token"))
        );
        assert!(matches!(
            client.acknowledge_message(1, 2).await,
            Err(Error::Http {
                status: 403,
                code: Some(50013),
                ..
            })
        ));
        assert!(matches!(
            client.acknowledge_message(1, 2).await,
            Err(Error::Transport)
        ));
        assert!(client.acknowledge_message(1, 2).await.is_ok());
        assert_eq!(fake.requests.lock().unwrap().len(), 4);
    }
    #[tokio::test]
    async fn message_mutations_do_not_retry_transport_failures() {
        let (client, fake) = client(vec![
            Err(TransportError::Timeout),
            Err(TransportError::Timeout),
        ]);
        assert!(matches!(
            client.edit_message(1, 2, "x".into()).await,
            Err(Error::Transport)
        ));
        assert!(matches!(
            client.delete_message(1, 2).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn messages_around_authenticates_clamps_and_sorts() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![
            response(
                200,
                json!([message("12"), message("10"), message("11")]),
                &[],
            ),
            response(200, json!([]), &[]),
            response(200, json!([]), &[]),
        ]);
        let page = client.messages_around(10, u64::MAX, 50).await.unwrap();
        assert_eq!(
            page.iter().map(|m| m.id.0).collect::<Vec<_>>(),
            [10, 11, 12]
        );
        client.messages_around(10, 11, 0).await.unwrap();
        client.messages_around(10, 11, u32::MAX).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            format!(
                "https://discord.com/api/v9/channels/10/messages?limit=50&around={}",
                u64::MAX
            )
        );
        assert!(requests[1].1.url.ends_with("?limit=1&around=11"));
        assert!(requests[2].1.url.ends_with("?limit=100&around=11"));
        for (_, request) in requests.iter() {
            assert_eq!(request.method, "GET");
            assert!(request.body.is_none());
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
    }
    #[tokio::test]
    async fn messages_around_propagates_http_and_transport_errors() {
        let (client, fake) = client(vec![
            response(401, json!({"message":"bad secret-token","code": 42}), &[]),
            Err(TransportError::Timeout),
        ]);
        assert!(
            matches!(client.messages_around(1, 2, 10).await, Err(Error::AuthInvalid { code: Some(42), message, .. }) if !message.contains("secret-token"))
        );
        assert!(matches!(
            client.messages_around(1, 2, 10).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn messages_are_sorted_and_send_has_idempotency_nonce() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![
            response(200, json!([message("4"), message("3")]), &[]),
            response(200, message("5"), &[]),
        ]);
        let messages = client.messages(10, Some(6), 2).await.unwrap();
        assert_eq!(messages.iter().map(|m| m.id.0).collect::<Vec<_>>(), [3, 4]);
        client
            .send_message(10, "hi".into(), "123".into(), Some(4))
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert!(requests[0].1.url.ends_with("limit=2&before=6"));
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["nonce"], "123");
        assert_eq!(body["enforce_nonce"], true);
        assert_eq!(body["message_reference"]["message_id"], "4");
    }
    #[tokio::test]
    async fn attachments_use_authenticated_multipart_and_preserve_message_fields() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"5","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"}),
            &[],
        )]);
        let files = vec![
            UploadAttachment {
                filename: "a.txt".into(),
                bytes: b"panecord-boundary-0\0data".to_vec(),
            },
            UploadAttachment {
                filename: "b.bin".into(),
                bytes: vec![0, 255, 1],
            },
        ];
        client
            .send_message_with_attachments(10, "hello".into(), "123".into(), Some(4), files)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let request = &requests[0].1;
        assert!(request.url.ends_with("/channels/10/messages"));
        assert!(
            request
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert!(
            request
                .headers
                .iter()
                .any(|h| h.name == "Content-Type"
                    && h.value.ends_with("boundary=panecord-boundary-1"))
        );
        let body = request.body.as_ref().unwrap();
        let text = String::from_utf8_lossy(body);
        assert!(text.contains("name=\"files[0]\"; filename=\"a.txt\""));
        assert!(text.contains("name=\"files[1]\"; filename=\"b.bin\""));
        assert!(body.windows(3).any(|w| w == [0, 255, 1]));
        let json = text
            .split("Content-Type: application/json\r\n\r\n")
            .nth(1)
            .unwrap()
            .split("\r\n--panecord-boundary-1")
            .next()
            .unwrap();
        let payload: serde_json::Value = serde_json::from_str(json).unwrap();
        assert_eq!(payload["content"], "hello");
        assert_eq!(payload["nonce"], "123");
        assert_eq!(payload["enforce_nonce"], true);
        assert_eq!(payload["message_reference"]["message_id"], "4");
        assert_eq!(
            payload["attachments"],
            json!([{"id":0,"filename":"a.txt"},{"id":1,"filename":"b.bin"}])
        );
    }
    #[test]
    fn attachment_boundary_search_is_bounded() {
        let bytes = (0..16)
            .map(|n| format!("panecord-boundary-{n}\n"))
            .collect::<String>()
            .into_bytes();
        assert!(matches!(
            multipart_body(
                "".into(),
                "1".into(),
                None,
                &[UploadAttachment {
                    filename: "fixture.txt".into(),
                    bytes
                }]
            ),
            Err(Error::MultipartBoundaryCollision)
        ));
    }
    #[tokio::test]
    async fn attachments_reject_invalid_input_and_do_not_retry_transport_failure() {
        let (client, fake) = client(vec![Err(TransportError::Timeout)]);
        let file = |name: &str, bytes: Vec<u8>| UploadAttachment {
            filename: name.into(),
            bytes,
        };
        for name in ["", "a\r\nb", "a\"b", "a/b", "a\\b"] {
            assert!(matches!(
                client
                    .send_message_with_attachments(
                        1,
                        "".into(),
                        "1".into(),
                        None,
                        vec![file(name, vec![])]
                    )
                    .await,
                Err(Error::InvalidAttachmentFilename)
            ));
        }
        assert!(matches!(
            client
                .send_message_with_attachments(1, "".into(), "1".into(), None, vec![])
                .await,
            Err(Error::InvalidAttachmentCount)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![0; MAX_ATTACHMENT_BYTES + 1])]
                )
                .await,
            Err(Error::AttachmentTooLarge)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![
                        file("a", vec![0; MAX_ATTACHMENT_BYTES]),
                        file("b", vec![0; MAX_ATTACHMENT_BYTES])
                    ]
                )
                .await,
            Err(Error::MultipartTooLarge)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![])]
                )
                .await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
        client.cancel();
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![])]
                )
                .await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn refresh_urls_batches_by_fifty() {
        let urls: Vec<String> = (0..51)
            .map(|i| format!("https://cdn.discordapp.com/attachments/1/{i}/a.png?ex=1&is=2&hm=3"))
            .collect();
        let pair = |i: usize| json!({"original":urls[i],"refreshed":format!("{}&fresh", urls[i])});
        let (client, fake) = client(vec![
            response(
                200,
                json!({"refreshed_urls":(0..50).map(pair).collect::<Vec<_>>()}),
                &[],
            ),
            response(200, json!({"refreshed_urls":[pair(50)]}), &[]),
        ]);
        let refreshed = client.refresh_attachment_urls(&urls).await.unwrap();
        assert_eq!(refreshed.len(), 51);
        assert_eq!(refreshed[50].0, urls[50]);
        assert!(refreshed[50].1.ends_with("&fresh"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "POST");
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/api/v9/attachments/refresh-urls")
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["attachment_urls"].as_array().unwrap().len(), 50);
    }
    #[test]
    fn bucket_limits_share_only_within_major_resource_and_global_affects_all() {
        let mut rates = Rates::default();
        let limited = response(
            200,
            json!({}),
            &[
                ("X-RateLimit-Bucket", "same"),
                ("X-RateLimit-Remaining", "0"),
                ("X-RateLimit-Reset-After", "5"),
            ],
        )
        .unwrap();
        rates.observe("GET /channels/1/messages", "/channels/1", &limited);
        let shared = response(200, json!({}), &[("X-RateLimit-Bucket", "same")]).unwrap();
        rates.observe("POST /channels/1/messages", "/channels/1", &shared);
        rates.observe("GET /channels/2/messages", "/channels/2", &shared);
        assert!(rates.deadline("POST /channels/1/messages").is_some());
        assert!(rates.deadline("GET /channels/2/messages").is_none());
        rates.observe(
            "anything",
            "/",
            &response(429, json!({"retry_after":7,"global":true}), &[]).unwrap(),
        );
        assert!(rates.deadline("GET /channels/2/messages").is_some());
    }
}

#[cfg(test)]
mod cancellation_tests {
    use super::*;
    struct Blocking {
        started: tokio::sync::Notify,
        count: std::sync::atomic::AtomicUsize,
    }
    #[async_trait::async_trait]
    impl Http for Blocking {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, pc_transport::TransportError> {
            self.count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.started.notify_one();
            std::future::pending().await
        }
    }
    #[tokio::test]
    async fn relationship_write_cancels_inflight_without_retry() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let request = client.clone();
        let task = tokio::spawn(async move { request.block_user(1, 2).await });
        transport.started.notified().await;
        client.cancel();
        assert!(matches!(task.await.unwrap(), Err(Error::Cancelled)));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn acknowledgement_cancels_inflight_and_queued_requests() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.acknowledge_message(1, 2).await });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move { second.acknowledge_message(1, 3).await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client.acknowledge_message(1, 4).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn messages_around_cancels_inflight_and_queued_requests() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.messages_around(1, 2, 50).await });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move { second.messages_around(1, 3, 50).await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client.messages_around(1, 4, 50).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn logout_cancels_inflight_and_queued_posts() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move {
            first
                .send_message(1, "first".into(), "1".into(), None)
                .await
        });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move {
            second
                .send_message(1, "second".into(), "2".into(), None)
                .await
        });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client
                .send_message(3, "after".into(), "3".into(), None)
                .await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test(start_paused = true)]
    async fn logout_cancels_rate_limit_wait_without_retry() {
        let (client, fake) = super::tests::client(vec![super::tests::response(
            429,
            serde_json::json!({"retry_after":5}),
            &[],
        )]);
        let client = Arc::new(client);
        let request = client.clone();
        let task = tokio::spawn(async move { request.current_user().await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(task.await.unwrap(), Err(Error::Cancelled)));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
}

#[cfg(test)]
mod protection_tests {
    use super::tests::{client, response};
    use super::*;
    use serde_json::json;

    #[tokio::test(start_paused = true)]
    async fn breaker_counts_exactly_100_and_expires_with_logout_escape() {
        let mut replies = vec![];
        for i in 0..100 {
            replies.push(response(if i == 0 { 401 } else { 403 }, json!({}), &[]));
        }
        replies.push(response(204, json!(null), &[]));
        replies.push(response(200, json!({"id":"1"}), &[]));
        let (client, fake) = client(replies);
        for _ in 0..100 {
            assert!(client.current_user().await.is_err());
        }
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited {
                retry_after_ms: 600_000,
                global: true,
                ..
            })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 100);
        client.logout().await;
        assert!(
            fake.requests.lock().unwrap()[100]
                .1
                .url
                .ends_with("/auth/logout")
        );
        tokio::time::advance(RETENTION - Duration::from_millis(1)).await;
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited {
                retry_after_ms: 1,
                ..
            })
        ));
        tokio::time::advance(Duration::from_millis(1)).await;
        client.current_user().await.unwrap();
        assert!(client.rates.lock().await.invalid.is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn shared_429_is_exempt_but_other_429_counts_and_retries_stop() {
        let (client, fake) = client(vec![
            response(
                429,
                json!({"retry_after":11}),
                &[("X-RateLimit-Scope", "shared")],
            ),
            response(429, json!({"retry_after":1}), &[]),
        ]);
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited { .. })
        ));
        assert!(client.rates.lock().await.invalid.is_empty());
        tokio::time::advance(Duration::from_secs(11)).await;
        {
            let mut rates = client.rates.lock().await;
            for _ in 0..99 {
                rates.invalid.push_back(Instant::now());
            }
        }
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited { global: true, .. })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
        assert_eq!(client.rates.lock().await.invalid.len(), 100);
        client.cancel();
        assert!(matches!(client.current_user().await, Err(Error::Cancelled)));
    }

    #[tokio::test(start_paused = true)]
    async fn route_normalization_and_idle_retention_are_bounded() {
        let (client, _) = client(
            (0..1000)
                .map(|_| response(204, json!(null), &[("X-RateLimit-Bucket", "messages")]))
                .collect(),
        );
        for id in 1..=1000 {
            client.delete_message(1, id).await.unwrap();
        }
        let mut rates = client.rates.lock().await;
        assert_eq!(rates.gates.len(), 1);
        assert_eq!(rates.buckets.len(), 1);
        assert_ne!(
            route_key("DELETE", "/channels/1/messages/1"),
            route_key("PATCH", "/channels/1/messages/1")
        );
        assert_ne!(
            route_key("GET", "/channels/1/messages/1"),
            route_key("GET", "/channels/2/messages/1")
        );
        assert_ne!(
            route_key("GET", "/guilds/1/messages/search"),
            route_key("GET", "/guilds/2/messages/search")
        );
        assert_ne!(
            route_key("GET", "/channels/1/messages/search"),
            route_key("GET", "/channels/1/messages/1")
        );
        tokio::time::advance(RETENTION).await;
        drop(rates.gate("GET /users/@me").unwrap());
        assert_eq!(rates.gates.len(), 1);
        assert!(rates.buckets.is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn rolling_budget_and_bucket_churn_preserve_bounds_and_deadlines() {
        let mut rates = Rates::default();
        let forbidden = response(403, json!({}), &[]).unwrap();
        for _ in 0..50 {
            rates.observe("route", "/", &forbidden);
        }
        tokio::time::advance(Duration::from_secs(300)).await;
        for _ in 0..50 {
            rates.observe("route", "/", &forbidden);
        }
        assert!(rates.check_invalid().is_err());
        tokio::time::advance(Duration::from_secs(300)).await;
        assert!(rates.check_invalid().is_ok());
        assert_eq!(rates.invalid.len(), 50);
        rates = Rates::default();
        for i in 0..MAX_ROUTES + 10 {
            rates.observe(
                "route",
                "/channels/1",
                &response(
                    200,
                    json!({}),
                    &[
                        ("X-RateLimit-Bucket", &format!("bucket{i}")),
                        ("X-RateLimit-Remaining", "0"),
                        ("X-RateLimit-Reset-After", "3600"),
                    ],
                )
                .unwrap(),
            );
        }
        assert_eq!(rates.buckets.len(), 1);
        assert_eq!(rates.deadlines.len(), MAX_ROUTES);
        assert_eq!(
            rates.deadline("unrelated"),
            Some(Instant::now() + Duration::from_secs(3600))
        );
        tokio::time::advance(Duration::from_secs(3600)).await;
        drop(rates.gate("new").unwrap());
        assert!(rates.deadlines.is_empty());
        assert_eq!(major_resource("/users/@me/guilds/5/settings"), "/guilds/5");
        assert_eq!(major_resource("/channels/5/messages/6"), "/channels/5");
    }

    #[tokio::test(start_paused = true)]
    async fn active_normalized_route_stays_serial_under_capacity_pressure() {
        struct FirstBlocks {
            started: tokio::sync::Notify,
            release: tokio::sync::Notify,
            calls: std::sync::atomic::AtomicUsize,
        }
        #[async_trait::async_trait]
        impl Http for FirstBlocks {
            async fn send(
                &self,
                _: HttpRequest,
            ) -> Result<HttpResponse, pc_transport::TransportError> {
                if self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst) == 0 {
                    self.started.notify_one();
                    self.release.notified().await;
                    response(
                        204,
                        json!(null),
                        &[
                            ("X-RateLimit-Remaining", "0"),
                            ("X-RateLimit-Reset-After", "5"),
                        ],
                    )
                } else {
                    response(204, json!(null), &[])
                }
            }
        }
        let transport = Arc::new(FirstBlocks {
            started: Default::default(),
            release: Default::default(),
            calls: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.delete_message(1, 1).await });
        transport.started.notified().await;
        {
            let mut rates = client.rates.lock().await;
            for i in 0..MAX_ROUTES * 2 {
                drop(rates.gate(&format!("other{i}")).unwrap());
            }
        }
        let second = client.clone();
        let two = tokio::spawn(async move { second.delete_message(1, 2).await });
        tokio::task::yield_now().await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        transport.release.notify_one();
        one.await.unwrap().unwrap();
        tokio::task::yield_now().await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        tokio::time::advance(Duration::from_secs(4)).await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        tokio::time::advance(Duration::from_secs(1)).await;
        two.await.unwrap().unwrap();
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 2);
    }

    #[tokio::test(start_paused = true)]
    async fn capacity_never_evicts_live_gates_or_cooldowns() {
        let mut rates = Rates::default();
        let held = rates.gate("held").unwrap();
        for i in 1..MAX_ROUTES {
            drop(rates.gate(&format!("route{i}")).unwrap());
        }
        let limited = response(
            429,
            json!({"retry_after":3600}),
            &[("X-RateLimit-Bucket", "same")],
        )
        .unwrap();
        rates.observe("held", "/channels/1", &limited);
        for i in MAX_ROUTES..MAX_ROUTES * 2 {
            drop(rates.gate(&format!("route{i}")).unwrap());
        }
        assert!(Arc::ptr_eq(&held, &rates.gate("held").unwrap()));
        drop(held);
        tokio::time::advance(RETENTION).await;
        drop(rates.gate("new").unwrap());
        assert!(rates.gates.contains_key("held"));
        assert!(rates.deadline("held").unwrap() > Instant::now());
        tokio::time::advance(Duration::from_secs(3000)).await;
        drop(rates.gate("newer").unwrap());
        assert!(!rates.gates.contains_key("held"));
        assert!(rates.deadlines.is_empty());
        let mut held = Vec::new();
        for i in 0..MAX_ROUTES {
            held.push(rates.gate(&format!("active{i}")).unwrap());
        }
        assert!(matches!(
            rates.gate("overflow"),
            Err(Error::RateLimited { .. })
        ));
        assert!(rates.gates.len() <= MAX_ROUTES);
    }
}
