//! Single-target thread mutations. See docs/thread-actions.md for integration requirements.
use crate::{Error, HttpClient};

#[derive(Debug, thiserror::Error)]
pub enum ThreadActionError {
    #[error("invalid thread action input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

#[derive(Debug, Clone, Copy)]
pub enum ThreadParent {
    Text,
    Announcement,
}
#[derive(Debug, Clone, Copy)]
pub enum NewThreadKind {
    Public,
    Private { invitable: bool },
}

fn valid_name(name: &str) -> bool {
    (1..=100).contains(&name.chars().count())
}
fn valid_options(id: u64, name: &str, archive: Option<u16>, slowmode: Option<u32>) -> bool {
    id != 0
        && valid_name(name)
        && archive.is_none_or(|v| [60, 1440, 4320, 10080].contains(&v))
        && slowmode.is_none_or(|v| v <= 21600)
}
fn options(name: &str, archive: Option<u16>, slowmode: Option<u32>) -> serde_json::Value {
    let mut body = serde_json::json!({"name": name});
    if let Some(v) = archive {
        body["auto_archive_duration"] = v.into();
    }
    if let Some(v) = slowmode {
        body["rate_limit_per_user"] = v.into();
    }
    body
}
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ForumTag {
    pub id: pc_model::Snowflake,
    pub name: String,
    #[serde(default)]
    pub moderated: bool,
}
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ForumDetails {
    pub id: pc_model::Snowflake,
    pub guild_id: pc_model::Snowflake,
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(default)]
    pub flags: u64,
    #[serde(default)]
    pub available_tags: Vec<ForumTag>,
}
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ThreadContext {
    pub id: pc_model::Snowflake,
    pub guild_id: Option<pc_model::Snowflake>,
    pub parent_id: Option<pc_model::Snowflake>,
    #[serde(rename = "type")]
    pub kind: u8,
}
impl HttpClient {
    /// Fetch current channel identity before an administrative mutation.
    pub async fn thread_context(&self, channel: u64) -> Result<ThreadContext, ThreadActionError> {
        if channel == 0 {
            return Err(ThreadActionError::InvalidInput);
        }
        let result: ThreadContext = self
            .request("GET", format!("/channels/{channel}"), None)
            .await?;
        if result.id.0 != channel {
            return Err(ThreadActionError::InvalidInput);
        }
        Ok(result)
    }

    pub async fn forum_details(&self, channel: u64) -> Result<ForumDetails, ThreadActionError> {
        if channel == 0 {
            return Err(ThreadActionError::InvalidInput);
        }
        let details: ForumDetails = self
            .request("GET", format!("/channels/{channel}"), None)
            .await?;
        if details.id.0 != channel || details.kind != 15 || details.guild_id.0 == 0 {
            return Err(ThreadActionError::InvalidInput);
        }
        Ok(details)
    }

    /// Creates a text-only forum post. The initial message is part of the same
    /// non-retried mutation as the thread itself.
    pub async fn create_forum_post(
        &self,
        parent: u64,
        name: &str,
        content: &str,
        tags: &[u64],
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if !valid_options(parent, name, None, None)
            || content.trim().is_empty()
            || content.chars().count() > 2000
            || tags.len() > 5
            || tags.contains(&0)
            || tags
                .iter()
                .enumerate()
                .any(|(i, tag)| tags[..i].contains(tag))
        {
            return Err(ThreadActionError::InvalidInput);
        }
        let body = serde_json::json!({
            "name": name,
            "message": {"content": content, "allowed_mentions": {"parse": []}},
            "applied_tags": tags.iter().map(u64::to_string).collect::<Vec<_>>()
        });
        Ok(self
            .request_once(
                "POST",
                format!("/channels/{parent}/threads"),
                Some(body.to_string().into_bytes()),
            )
            .await?)
    }
    pub async fn create_thread_from_message(
        &self,
        parent: u64,
        _kind: ThreadParent,
        message: u64,
        name: &str,
        archive: Option<u16>,
        slowmode: Option<u32>,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if message == 0 || !valid_options(parent, name, archive, slowmode) {
            return Err(ThreadActionError::InvalidInput);
        }
        Ok(self
            .request_once(
                "POST",
                format!("/channels/{parent}/messages/{message}/threads"),
                Some(options(name, archive, slowmode).to_string().into_bytes()),
            )
            .await?)
    }
    pub async fn create_thread(
        &self,
        parent: u64,
        kind: NewThreadKind,
        name: &str,
        archive: Option<u16>,
        slowmode: Option<u32>,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if !valid_options(parent, name, archive, slowmode) {
            return Err(ThreadActionError::InvalidInput);
        }
        let mut body = options(name, archive, slowmode);
        match kind {
            NewThreadKind::Public => body["type"] = 11.into(),
            NewThreadKind::Private { invitable } => {
                body["type"] = 12.into();
                body["invitable"] = invitable.into();
            }
        }
        Ok(self
            .request_once(
                "POST",
                format!("/channels/{parent}/threads"),
                Some(body.to_string().into_bytes()),
            )
            .await?)
    }
    pub async fn join_thread(&self, id: u64) -> Result<(), ThreadActionError> {
        self.thread_membership(id, "PUT").await
    }
    pub async fn leave_thread(&self, id: u64) -> Result<(), ThreadActionError> {
        self.thread_membership(id, "DELETE").await
    }
    async fn thread_membership(&self, id: u64, method: &str) -> Result<(), ThreadActionError> {
        if id == 0 {
            return Err(ThreadActionError::InvalidInput);
        }
        Ok(self
            .request_once(method, format!("/channels/{id}/thread-members/@me"), None)
            .await?)
    }
    pub async fn rename_thread(
        &self,
        id: u64,
        name: &str,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if !valid_name(name) {
            return Err(ThreadActionError::InvalidInput);
        }
        self.patch_thread(id, serde_json::json!({"name": name}))
            .await
    }
    pub async fn archive_thread(
        &self,
        id: u64,
        archived: bool,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        self.patch_thread(id, serde_json::json!({"archived": archived}))
            .await
    }
    pub async fn lock_thread(
        &self,
        id: u64,
        locked: bool,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        self.patch_thread(id, serde_json::json!({"locked": locked}))
            .await
    }
    /// Replaces the tag set of an existing forum post. The caller is responsible
    /// for checking the tags against the parent forum's available tags; this
    /// only enforces the shape Discord accepts.
    pub async fn set_forum_post_tags(
        &self,
        id: u64,
        tags: &[u64],
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if id == 0
            || tags.len() > 5
            || tags.contains(&0)
            || tags
                .iter()
                .enumerate()
                .any(|(i, tag)| tags[..i].contains(tag))
        {
            return Err(ThreadActionError::InvalidInput);
        }
        self.patch_thread(
            id,
            serde_json::json!({"applied_tags": tags.iter().map(u64::to_string).collect::<Vec<_>>()}),
        )
        .await
    }
    async fn patch_thread(
        &self,
        id: u64,
        body: serde_json::Value,
    ) -> Result<pc_model::Channel, ThreadActionError> {
        if id == 0 {
            return Err(ThreadActionError::InvalidInput);
        }
        Ok(self
            .request_once(
                "PATCH",
                format!("/channels/{id}"),
                Some(body.to_string().into_bytes()),
            )
            .await?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;
    #[tokio::test]
    async fn context_rejects_mismatched_identity() {
        let (c, f) = client(vec![response(
            200,
            json!({"id":"2","guild_id":"3","type":0}),
            &[],
        )]);
        assert!(c.thread_context(1).await.is_err());
        assert!(c.thread_context(0).await.is_err());
        assert_eq!(f.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn wire_contract_and_validation() {
        let channel = json!({"id":"22","type":11});
        let (c, f) = client(vec![
            response(200, channel.clone(), &[]),
            response(200, channel.clone(), &[]),
            response(204, serde_json::Value::Null, &[]),
            response(204, serde_json::Value::Null, &[]),
            response(200, channel.clone(), &[]),
            response(200, channel.clone(), &[]),
            response(200, channel, &[]),
        ]);
        c.create_thread_from_message(
            1,
            ThreadParent::Announcement,
            2,
            "hello",
            Some(60),
            Some(21600),
        )
        .await
        .unwrap();
        c.create_thread(
            1,
            NewThreadKind::Private { invitable: false },
            "private",
            None,
            None,
        )
        .await
        .unwrap();
        c.join_thread(22).await.unwrap();
        c.leave_thread(22).await.unwrap();
        c.rename_thread(22, "new").await.unwrap();
        c.archive_thread(22, false).await.unwrap();
        c.lock_thread(22, true).await.unwrap();
        assert!(
            c.create_thread(1, NewThreadKind::Public, "", None, None)
                .await
                .is_err()
        );
        assert!(
            c.create_thread(1, NewThreadKind::Public, &"a".repeat(101), None, None)
                .await
                .is_err()
        );
        assert!(
            c.create_thread(1, NewThreadKind::Public, "x", Some(61), None)
                .await
                .is_err()
        );
        assert!(
            c.create_thread(1, NewThreadKind::Public, "x", None, Some(21601))
                .await
                .is_err()
        );
        assert!(c.join_thread(0).await.is_err());
        let req = f.requests.lock().unwrap();
        assert_eq!(req.len(), 7);
        let urls: Vec<_> = req
            .iter()
            .map(|(_, r)| (r.method.as_str(), r.url.as_str()))
            .collect();
        assert_eq!(
            urls,
            vec![
                (
                    "POST",
                    "https://discord.com/api/v9/channels/1/messages/2/threads"
                ),
                ("POST", "https://discord.com/api/v9/channels/1/threads"),
                (
                    "PUT",
                    "https://discord.com/api/v9/channels/22/thread-members/@me"
                ),
                (
                    "DELETE",
                    "https://discord.com/api/v9/channels/22/thread-members/@me"
                ),
                ("PATCH", "https://discord.com/api/v9/channels/22"),
                ("PATCH", "https://discord.com/api/v9/channels/22"),
                ("PATCH", "https://discord.com/api/v9/channels/22")
            ]
        );
        let body = |i: usize| {
            serde_json::from_slice::<serde_json::Value>(req[i].1.body.as_ref().unwrap()).unwrap()
        };
        assert_eq!(
            body(0),
            json!({"name":"hello","auto_archive_duration":60,"rate_limit_per_user":21600})
        );
        assert_eq!(
            body(1),
            json!({"name":"private","type":12,"invitable":false})
        );
        assert_eq!(body(4), json!({"name":"new"}));
        assert_eq!(body(5), json!({"archived":false}));
        assert_eq!(body(6), json!({"locked":true}));
    }
    #[tokio::test]
    async fn forum_post_sends_message_and_tags_once() {
        let (c, f) = client(vec![response(200, json!({"id":"22","type":11}), &[])]);
        c.create_forum_post(1, "Topic", "Hello", &[2, 3])
            .await
            .unwrap();
        assert!(c.create_forum_post(1, "Topic", " ", &[]).await.is_err());
        assert!(
            c.create_forum_post(1, "Topic", "Hi", &[2, 2])
                .await
                .is_err()
        );
        assert!(
            c.create_forum_post(1, "Topic", "Hi", &[1, 2, 3, 4, 5, 6])
                .await
                .is_err()
        );
        let req = f.requests.lock().unwrap();
        assert_eq!(req.len(), 1);
        assert_eq!(
            req[0].1.url,
            "https://discord.com/api/v9/channels/1/threads"
        );
        let body: serde_json::Value =
            serde_json::from_slice(req[0].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(
            body,
            json!({"name":"Topic", "message":{"content":"Hello", "allowed_mentions":{"parse":[]}}, "applied_tags":["2", "3"]})
        );
    }
    #[tokio::test]
    async fn forum_post_tags_are_replaced_in_one_patch() {
        let (c, f) = client(vec![
            response(
                200,
                json!({"id":"22","type":11,"applied_tags":["2","3"]}),
                &[],
            ),
            response(200, json!({"id":"22","type":11,"applied_tags":[]}), &[]),
        ]);
        let post = c.set_forum_post_tags(22, &[2, 3]).await.unwrap();
        assert_eq!(post.applied_tags.len(), 2);
        c.set_forum_post_tags(22, &[]).await.unwrap();
        for bad in [vec![0], vec![1, 1], vec![1, 2, 3, 4, 5, 6]] {
            assert!(c.set_forum_post_tags(22, &bad).await.is_err());
        }
        assert!(c.set_forum_post_tags(0, &[1]).await.is_err());
        let req = f.requests.lock().unwrap();
        assert_eq!(req.len(), 2);
        assert_eq!(req[0].1.method, "PATCH");
        assert_eq!(req[0].1.url, "https://discord.com/api/v9/channels/22");
        let body = |i: usize| {
            serde_json::from_slice::<serde_json::Value>(req[i].1.body.as_ref().unwrap()).unwrap()
        };
        assert_eq!(body(0), json!({"applied_tags":["2","3"]}));
        assert_eq!(body(1), json!({"applied_tags":[]}));
    }
    #[tokio::test]
    async fn errors_are_redacted_and_not_retried() {
        let (c, f) = client(vec![response(
            429,
            json!({"message":"secret-token","retry_after":0}),
            &[],
        )]);
        let e = c.join_thread(1).await.unwrap_err();
        assert!(!format!("{e:?} {e}").contains("secret-token"));
        assert!(matches!(
            e,
            ThreadActionError::Http(Error::RateLimited { .. })
        ));
        assert_eq!(f.requests.lock().unwrap().len(), 1);
    }
}
