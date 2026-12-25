use crate::*;
#[derive(Clone, uniffi::Record)]
pub struct ForumTagView {
    pub id: u64,
    pub name: String,
    pub moderated: bool,
    /// A custom emoji, when the tag carries one. Discord allows an emoji id or a unicode emoji
    /// name, never both.
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}
/// One tag as the client sends it. `id` is absent for a tag Discord has not created yet,
/// which is how a new tag joins the set.
#[derive(Clone, uniffi::Record)]
pub struct ForumTagInput {
    pub id: Option<u64>,
    pub name: String,
    pub moderated: bool,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct ForumDetailsView {
    pub channel: u64,
    pub guild: u64,
    pub require_tag: bool,
    pub tags: Vec<ForumTagView>,
}

#[derive(Clone, uniffi::Record)]
pub struct ActiveForumPage {
    pub threads: Vec<AccountChannel>,
    pub next_offset: Option<u32>,
    pub pinned_thread_ids: Vec<u64>,
    pub starter_messages: Vec<MessageView>,
}

#[derive(Clone, uniffi::Record)]
pub struct ForumPostSummary {
    pub channel: AccountChannel,
    pub pinned: Option<bool>,
}

fn action_error(
    error: pc_http::thread_actions::ThreadActionError,
    hub: &pc_store::ChangeHub,
) -> CoreError {
    match error {
        pc_http::thread_actions::ThreadActionError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid forum request".into(),
        },
    }
}

fn wrong_forum_scope() -> CoreError {
    CoreError::InvalidState {
        message: "Expected a forum in this guild".into(),
    }
}

/// Whether the account may add or remove moderator-only tags in this forum or media
/// channel. An incomplete projection reads as no.
fn may_moderate_tags(account: &pc_account::AccountState, guild: u64, channel: u64) -> bool {
    use pc_account::permissions::{MANAGE_CHANNELS, MANAGE_THREADS, Visibility};
    account.current_user_channel_permission(
        &guild.to_string(),
        &channel.to_string(),
        MANAGE_THREADS | MANAGE_CHANNELS,
    ) == Visibility::Allowed
}

/// Every requested tag must exist. Without moderation rights the moderator-only tags
/// must stay exactly as they already are on the post.
fn tags_permitted(
    available: &[pc_http::thread_actions::ForumTag],
    current: &[pc_model::Snowflake],
    requested: &[u64],
    moderator: bool,
) -> bool {
    requested
        .iter()
        .all(|id| available.iter().any(|t| t.id.0 == *id))
        && (moderator
            || available
                .iter()
                .filter(|t| t.moderated)
                .all(|t| requested.contains(&t.id.0) == current.contains(&t.id)))
}

async fn verify_forum_parent(
    rest: &pc_http::HttpClient,
    changes: &pc_store::ChangeHub,
    guild: u64,
    parent: u64,
    cached: bool,
) -> Result<(), CoreError> {
    if cached {
        return Ok(());
    }
    let context = rest
        .thread_context(parent)
        .await
        .map_err(|error| action_error(error, changes))?;
    if context.guild_id.map(|id| id.0) != Some(guild) || !matches!(context.kind, 15 | 16) {
        return Err(wrong_forum_scope());
    }
    Ok(())
}

impl PaneClient {
    fn forum_parent_is_cached(&self, guild: u64, parent: u64) -> Result<bool, CoreError> {
        let guild_id = guild.to_string();
        let parent_id = parent.to_string();
        if self
            .account
            .channel_guild(&parent_id)
            .is_some_and(|known| known != guild_id)
        {
            return Err(wrong_forum_scope());
        }
        let known_kind = self.account.guild_channels(&guild_id).and_then(|channels| {
            channels
                .iter()
                .find(|channel| channel.id == parent_id)
                .and_then(|channel| channel.kind)
        });
        match known_kind {
            Some(15 | 16) => Ok(true),
            Some(_) => Err(wrong_forum_scope()),
            None => Ok(false),
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Reads the current metadata of one forum post, including an archived post.
    pub async fn forum_post(
        &self,
        guild: u64,
        parent: u64,
        thread: u64,
    ) -> Result<ForumPostSummary, CoreError> {
        if guild == 0
            || parent == 0
            || thread == 0
            || guild == parent
            || thread == guild
            || thread == parent
        {
            return Err(CoreError::InvalidState {
                message: "Invalid forum request".into(),
            });
        }
        let cached = self.forum_parent_is_cached(guild, parent)?;
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            verify_forum_parent(&rest, &changes, guild, parent, cached).await?;
            let post = rest
                .forum_post(guild, parent, thread)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(ForumPostSummary {
                channel: post.channel.into(),
                pinned: post.pinned,
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// A page of active forum posts. Search offsets are distinct from public archive cursors.
    pub async fn active_forum_posts(
        &self,
        guild: u64,
        parent: u64,
        offset: u32,
    ) -> Result<ActiveForumPage, CoreError> {
        if guild == 0
            || parent == 0
            || guild == parent
            || offset >= pc_http::forum_posts::MAX_ACTIVE_FORUM_POSTS
        {
            return Err(CoreError::InvalidState {
                message: "Invalid forum request".into(),
            });
        }
        let cached = self.forum_parent_is_cached(guild, parent)?;
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        let navigation = self.navigation.clone();
        rt().spawn(async move {
            verify_forum_parent(&rest, &changes, guild, parent, cached).await?;
            let page = rest
                .active_forum_posts(guild, parent, offset)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            Ok(ActiveForumPage {
                threads: page.threads.into_iter().map(Into::into).collect(),
                next_offset: page.next_offset,
                pinned_thread_ids: page.pinned_thread_ids,
                starter_messages: page
                    .starter_messages
                    .iter()
                    .map(|message| projector.project(message))
                    .collect(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn forum_details(
        &self,
        guild: u64,
        channel: u64,
    ) -> Result<ForumDetailsView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let d = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if d.guild_id.0 != guild {
                return Err(CoreError::InvalidState {
                    message: "Forum guild mismatch".into(),
                });
            }
            Ok(ForumDetailsView {
                channel,
                guild,
                require_tag: d.flags & 16 != 0,
                tags: d
                    .available_tags
                    .into_iter()
                    .map(|t| ForumTagView {
                        id: t.id.0,
                        name: t.name,
                        moderated: t.moderated,
                        emoji_id: t.emoji_id.map(|id| id.0),
                        emoji_name: t.emoji_name,
                    })
                    .collect(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn create_forum_post(
        &self,
        guild: u64,
        channel: u64,
        name: String,
        content: String,
        tags: Vec<u64>,
    ) -> Result<AccountChannel, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let d = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if d.guild_id.0 != guild
                || (d.flags & 16 != 0 && tags.is_empty())
                || !tags_permitted(
                    &d.available_tags,
                    &[],
                    &tags,
                    may_moderate_tags(&account, guild, channel),
                )
            {
                return Err(CoreError::InvalidState {
                    message: "Forum tags or guild are invalid".into(),
                });
            }
            let post = rest
                .create_forum_post(channel, &name, &content, &tags)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if post.id.0 == 0
                || post.parent_id.map(|p| p.0) != Some(channel)
                || post.guild_id.is_some_and(|g| g.0 != guild)
                || u8::from(post.kind) != 11
            {
                return Err(CoreError::InvalidState {
                    message: "Invalid forum post response; refresh before trying again".into(),
                });
            }
            Ok(post.into())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Creates a forum post whose first message carries attachments. A post needs text or
    /// at least one file; the thread and its first message stay one mutation.
    pub async fn create_forum_post_with_attachments(
        &self,
        guild: u64,
        channel: u64,
        name: String,
        content: String,
        tags: Vec<u64>,
        files: Vec<UploadFile>,
    ) -> Result<AccountChannel, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let d = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if d.guild_id.0 != guild
                || (d.flags & 16 != 0 && tags.is_empty())
                || !tags_permitted(
                    &d.available_tags,
                    &[],
                    &tags,
                    may_moderate_tags(&account, guild, channel),
                )
            {
                return Err(CoreError::InvalidState {
                    message: "Forum tags or guild are invalid".into(),
                });
            }
            let files = files
                .into_iter()
                .map(|file| pc_http::UploadAttachment {
                    filename: file.filename,
                    bytes: file.bytes,
                    duration_secs: file.duration_secs,
                    waveform: file.waveform,
                })
                .collect();
            let post = rest
                .create_forum_post_with_attachments(channel, &name, &content, &tags, files)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if post.id.0 == 0
                || post.parent_id.map(|p| p.0) != Some(channel)
                || post.guild_id.is_some_and(|g| g.0 != guild)
                || u8::from(post.kind) != 11
            {
                return Err(CoreError::InvalidState {
                    message: "Invalid forum post response; refresh before trying again".into(),
                });
            }
            Ok(post.into())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Replaces the tags of an existing forum post. The parent forum is read
    /// first so a tag the forum does not offer, or a moderator-only tag, is
    /// rejected before the mutation.
    pub async fn set_forum_post_tags(
        &self,
        guild: u64,
        channel: u64,
        tags: Vec<u64>,
    ) -> Result<AccountChannel, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let post = rest
                .thread_context(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if post.guild_id.map(|g| g.0) != Some(guild) || post.kind != 11 {
                return Err(CoreError::InvalidState {
                    message: "Only a forum post in this guild can be retagged".into(),
                });
            }
            let parent = post.parent_id.map(|p| p.0).ok_or(CoreError::InvalidState {
                message: "Forum post has no parent channel".into(),
            })?;
            let details = rest
                .forum_details(parent)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if details.guild_id.0 != guild
                || !tags_permitted(
                    &details.available_tags,
                    &post.applied_tags,
                    &tags,
                    may_moderate_tags(&account, guild, parent),
                )
            {
                return Err(CoreError::InvalidState {
                    message: "Forum tags or guild are invalid".into(),
                });
            }
            let updated = rest
                .set_forum_post_tags(channel, &tags)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if updated.id.0 != channel {
                return Err(CoreError::InvalidState {
                    message: "Invalid forum post response; refresh before trying again".into(),
                });
            }
            Ok(updated.into())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Replace a forum channel's whole tag set. Discord has no per-tag route, so a rename,
    /// a reorder, an addition and a deletion are all one `PATCH` of `available_tags`. A tag
    /// with no id is new and gets one back.
    pub async fn set_forum_tags(
        &self,
        guild: u64,
        channel: u64,
        tags: Vec<ForumTagInput>,
    ) -> Result<Vec<ForumTagView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let details = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if details.guild_id.0 != guild {
                return Err(CoreError::InvalidState {
                    message: "Forum guild mismatch".into(),
                });
            }
            let inputs: Vec<_> = tags
                .into_iter()
                .map(|tag| pc_http::thread_actions::ForumTagInput {
                    id: tag.id,
                    name: tag.name,
                    moderated: tag.moderated,
                    emoji_id: tag.emoji_id,
                    emoji_name: tag.emoji_name,
                })
                .collect();
            let updated = rest
                .set_forum_tags(channel, &inputs)
                .await
                .map_err(|e| action_error(e, &hub))?;
            Ok(updated
                .into_iter()
                .map(|t| ForumTagView {
                    id: t.id.0,
                    name: t.name,
                    moderated: t.moderated,
                    emoji_id: t.emoji_id.map(|id| id.0),
                    emoji_name: t.emoji_name,
                })
                .collect())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Http {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for Http {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.url.contains("/threads/search?") {
                assert_eq!(request.method, "GET");
                serde_json::json!({
                    "threads": [{"id":"3","parent_id":"1","type":11,"flags":2,"name":"Topic"}],
                    "first_messages": [{
                        "id":"3","channel_id":"3",
                        "author":{"id":"4","username":"author"},
                        "timestamp":"2026-01-01T00:00:00Z",
                        "content":"First message"
                    }],
                    "has_more":true,
                })
            } else if request.method == "GET" && request.url.ends_with("/channels/3") {
                serde_json::json!({
                    "id":"3", "parent_id":"1", "type":11, "name":"Topic", "flags":0,
                    "last_message_id":"9", "message_count":0, "thread_metadata":{"archived":true}
                })
            } else if request.method == "GET" {
                assert!(request.url.ends_with("/channels/1"));
                serde_json::json!({"id":"1","guild_id":"2","type":15,"flags":16,"available_tags":[{"id":"7","name":"Help","moderated":false},{"id":"8","name":"Staff","moderated":true}]})
            } else {
                assert_eq!(request.method, "POST");
                assert!(request.url.ends_with("/channels/1/threads"));
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["message"]["content"], "First message");
                assert_eq!(
                    body["message"]["allowed_mentions"],
                    serde_json::json!({"parse":[]})
                );
                assert_eq!(body["applied_tags"], serde_json::json!(["7"]));
                serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"name":"Topic","thread_metadata":{"archived":false}})
            };
            self.requests.lock().unwrap().push(request);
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
            unreachable!("offline forum fixture must not connect")
        }
    }

    #[tokio::test]
    async fn active_forum_bridge_projects_pins_and_read_only_starters() {
        let http = Arc::new(Http {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let page = client.active_forum_posts(2, 1, 0).await.unwrap();
        assert_eq!(page.threads[0].id, 3);
        assert_eq!(page.next_offset, Some(1));
        assert_eq!(page.pinned_thread_ids, [3]);
        let [starter] = page.starter_messages.as_slice() else {
            panic!("expected the projected starter");
        };
        assert_eq!(starter.id, 3);
        assert_eq!(starter.channel_id, 3);
        assert_eq!(starter.guild_id, Some(2));
        assert_eq!(starter.author.id, 4);
        assert_eq!(starter.content, "First message");
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[0].url.ends_with("/channels/1"));
        assert!(requests[1].url.contains("/channels/1/threads/search?"));
    }

    #[tokio::test]
    async fn forum_post_bridge_checks_parent_scope_and_projects_archived_summary() {
        let http = Arc::new(Http {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));

        assert!(client.forum_post(2, 1, 0).await.is_err());
        assert!(client.forum_post(9, 1, 3).await.is_err());
        let uncached = client.forum_post(2, 1, 3).await.unwrap();
        assert_eq!(uncached.channel.id, 3);

        client
            .account
            .apply_ready(serde_json::json!({
                "user":{"id":"7"},
                "guilds":[{"id":"2", "channels":[{"id":"1", "type":16}, {"id":"4", "type":0}]}],
            }))
            .unwrap();
        assert!(client.forum_post(9, 1, 3).await.is_err());
        assert!(client.forum_post(2, 4, 3).await.is_err());
        let cached = client.forum_post(2, 1, 3).await.unwrap();
        assert_eq!(cached.channel.id, 3);
        assert_eq!(cached.channel.parent_id, Some(1));
        assert_eq!(cached.channel.guild_id, Some(2));
        assert_eq!(cached.channel.last_message_id, Some(9));
        assert_eq!(cached.channel.message_count, Some(0));
        assert_eq!(cached.channel.thread_archived, Some(true));
        assert_eq!(cached.pinned, Some(false));

        let requests = http.requests.lock().unwrap();
        let [foreign_parent, valid_parent, uncached_post, cached_post] = requests.as_slice() else {
            panic!(
                "expected one parent lookup per uncached request and no lookup for cached parents"
            );
        };
        for request in [foreign_parent, valid_parent] {
            assert!(request.url.ends_with("/channels/1"));
        }
        for request in [uncached_post, cached_post] {
            assert!(request.url.ends_with("/channels/3"));
        }
    }

    #[tokio::test]
    async fn bridge_validates_metadata_before_one_post_and_returns_server_thread() {
        let http = Arc::new(Http {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let details = client.forum_details(2, 1).await.unwrap();
        assert!(details.require_tag);
        assert!(details.tags[1].moderated);
        for (guild, tags) in [(9, vec![7]), (2, vec![]), (2, vec![8]), (2, vec![99])] {
            assert!(
                client
                    .create_forum_post(guild, 1, "Topic".into(), "First message".into(), tags)
                    .await
                    .is_err()
            );
        }
        let result = client
            .create_forum_post(2, 1, "Topic".into(), "First message".into(), vec![7])
            .await
            .unwrap();
        assert_eq!(result.id, 3);
        assert_eq!(result.thread_archived, Some(false));
        assert_eq!(
            http.requests
                .lock()
                .unwrap()
                .iter()
                .filter(|r| r.method == "POST")
                .count(),
            1
        );
    }
    struct MediaHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for MediaHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let tags = serde_json::json!([{"id":"7","name":"Help","moderated":false},{"id":"8","name":"Staff","moderated":true}]);
            let value = match (request.method.as_str(), request.url.as_str()) {
                ("GET", url) if url.ends_with("/channels/3") => {
                    serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"applied_tags":["8"]})
                }
                ("GET", url) if url.ends_with("/channels/1") => serde_json::json!(
                    {"id":"1","guild_id":"2","type":16,"flags":0,"available_tags":tags}
                ),
                ("PATCH", url) if url.ends_with("/channels/1") => serde_json::json!(
                    {"id":"1","guild_id":"2","type":16,"available_tags":tags}
                ),
                ("PATCH", url) if url.ends_with("/channels/3") => {
                    let body: serde_json::Value =
                        serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                    serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"applied_tags":body["applied_tags"]})
                }
                ("POST", url) if url.ends_with("/channels/1/threads") => serde_json::json!(
                    {"id":"3","guild_id":"2","parent_id":"1","type":11,"name":"Topic"}
                ),
                other => panic!("unexpected request {other:?}"),
            };
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    fn media_client(permissions: u64) -> (Arc<PaneClient>, Arc<MediaHttp>) {
        let http = Arc::new(MediaHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .account
            .apply_ready(serde_json::json!({"user":{"id":"5"},"guilds":[{
                "id":"2","owner_id":"6",
                "roles":[{"id":"2","permissions":permissions.to_string()}],
                "members":[{"user":{"id":"5"},"roles":[]}],
                "channels":[{"id":"1","type":16,"permission_overwrites":[]}]
            }]}))
            .unwrap();
        (client, http)
    }

    #[tokio::test]
    async fn a_member_cannot_add_or_remove_staff_tags_in_a_media_channel() {
        let (client, http) = media_client(1024);
        assert!(
            client
                .create_forum_post(2, 1, "Topic".into(), "Hi".into(), vec![8])
                .await
                .is_err()
        );
        // Post 3 already carries the staff tag: it may stay, but not be removed.
        assert!(client.set_forum_post_tags(2, 3, vec![7]).await.is_err());
        assert!(
            http.requests
                .lock()
                .unwrap()
                .iter()
                .all(|r| r.method == "GET")
        );
        assert!(client.set_forum_post_tags(2, 3, vec![7, 8]).await.is_ok());
    }

    #[tokio::test]
    async fn manage_threads_or_manage_channels_unlocks_staff_tags() {
        use pc_account::permissions::{MANAGE_CHANNELS, MANAGE_THREADS};
        for permission in [MANAGE_THREADS, MANAGE_CHANNELS] {
            let (client, _) = media_client(1024 | permission);
            client
                .create_forum_post(2, 1, "Topic".into(), "Hi".into(), vec![8])
                .await
                .unwrap();
            assert!(client.set_forum_post_tags(2, 3, vec![7]).await.is_ok());
            // The tag set of a media channel is editable too.
            client.set_forum_tags(2, 1, vec![]).await.unwrap();
        }
    }

    struct RetagHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for RetagHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = match (request.method.as_str(), request.url.as_str()) {
                ("GET", url) if url.ends_with("/channels/3") => {
                    serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11})
                }
                ("GET", url) if url.ends_with("/channels/1") => serde_json::json!({
                    "id":"1","guild_id":"2","type":15,"flags":0,
                    "available_tags":[{"id":"7","name":"Help","moderated":false},{"id":"8","name":"Staff","moderated":true}]
                }),
                ("PATCH", url) if url.ends_with("/channels/3") => {
                    let body: serde_json::Value =
                        serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                    serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"applied_tags":body["applied_tags"]})
                }
                other => panic!("unexpected request {other:?}"),
            };
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }
    #[tokio::test]
    async fn retagging_reads_the_parent_forum_before_one_patch() {
        let http = Arc::new(RetagHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        for (guild, tags) in [(9, vec![7]), (2, vec![8]), (2, vec![99]), (2, vec![0])] {
            assert!(client.set_forum_post_tags(guild, 3, tags).await.is_err());
        }
        let updated = client.set_forum_post_tags(2, 3, vec![7]).await.unwrap();
        assert_eq!(updated.id, 3);
        assert_eq!(updated.applied_tags, vec![7]);
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.iter().filter(|r| r.method == "PATCH").count(), 1);
        assert_eq!(requests.iter().filter(|r| r.method == "GET").count(), 9);
    }
}

#[cfg(test)]
mod upload_tests {
    use super::*;
    struct UploadHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for UploadHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "GET" {
                serde_json::json!({"id":"1","guild_id":"2","type":15,"flags":0,"available_tags":[{"id":"7","name":"Help","moderated":false}]})
            } else {
                let body = String::from_utf8_lossy(request.body.as_ref().unwrap()).to_string();
                assert!(body.contains("\"name\":\"Topic\""));
                assert!(body.contains("\"applied_tags\":[\"7\"]"));
                assert!(body.contains("\"attachments\":[{\"filename\":\"shot.png\",\"id\":0}]"));
                assert!(body.contains("filename=\"shot.png\""));
                serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"name":"Topic"})
            };
            self.requests.lock().unwrap().push(request);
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
            unreachable!("offline upload fixture must not connect")
        }
    }
    #[tokio::test]
    async fn a_post_with_attachments_goes_through_one_multipart_request() {
        let http = Arc::new(UploadHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let files = vec![UploadFile {
            filename: "shot.png".into(),
            bytes: vec![1, 2, 3],
            duration_secs: None,
            waveform: None,
        }];
        assert!(
            client
                .create_forum_post_with_attachments(
                    9,
                    1,
                    "Topic".into(),
                    "Look".into(),
                    vec![7],
                    files.clone()
                )
                .await
                .is_err()
        );
        assert!(
            client
                .create_forum_post_with_attachments(
                    2,
                    1,
                    "Topic".into(),
                    "Look".into(),
                    vec![99],
                    files.clone()
                )
                .await
                .is_err()
        );
        let post = client
            .create_forum_post_with_attachments(2, 1, "Topic".into(), "Look".into(), vec![7], files)
            .await
            .unwrap();
        assert_eq!(post.id, 3);
        assert_eq!(
            http.requests
                .lock()
                .unwrap()
                .iter()
                .filter(|r| r.method == "POST")
                .count(),
            1
        );
    }
}

#[cfg(test)]
mod tag_tests {
    use super::*;
    struct TagHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for TagHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "GET" {
                serde_json::json!({"id":"1","guild_id":"2","type":15,"flags":0,"available_tags":[{"id":"7","name":"Help","moderated":false}]})
            } else {
                serde_json::json!({"id":"1","guild_id":"2","type":15,"flags":0,"available_tags":[{"id":"7","name":"Help","moderated":false},{"id":"9","name":"Staff","moderated":true,"emoji_id":"99"}]})
            };
            self.requests.lock().unwrap().push(request);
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
            unreachable!("offline tag fixture must not connect")
        }
    }
    #[tokio::test]
    async fn replacing_the_tag_set_reads_the_guild_then_patches_once() {
        let http = Arc::new(TagHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let tags = client
            .set_forum_tags(
                2,
                1,
                vec![
                    ForumTagInput {
                        id: Some(7),
                        name: "Help".into(),
                        moderated: false,
                        emoji_id: None,
                        emoji_name: None,
                    },
                    ForumTagInput {
                        id: None,
                        name: "Staff".into(),
                        moderated: true,
                        emoji_id: None,
                        emoji_name: None,
                    },
                ],
            )
            .await
            .unwrap();
        assert_eq!(tags.len(), 2);
        assert_eq!(tags[1].id, 9);
        assert!(tags[1].moderated);
        assert!(
            client
                .set_forum_tags(
                    9,
                    1,
                    vec![ForumTagInput {
                        id: None,
                        name: "Help".into(),
                        moderated: false,
                        emoji_id: None,
                        emoji_name: None,
                    }]
                )
                .await
                .is_err(),
            "a guild mismatch is rejected before the patch"
        );
        let requests = http.requests.lock().unwrap();
        assert_eq!(
            requests.len(),
            3,
            "the mismatch reads the guild and never reaches the patch"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(requests[2].method, "GET");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "available_tags":[
                    {"id":"7","name":"Help","moderated":false},
                    {"name":"Staff","moderated":true}
                ]
            })
        );
    }
    #[tokio::test]
    async fn a_tag_emoji_survives_the_round_trip() {
        let http = Arc::new(TagHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let tags = client
            .set_forum_tags(
                2,
                1,
                vec![ForumTagInput {
                    id: Some(7),
                    name: "Help".into(),
                    moderated: false,
                    emoji_id: Some(99),
                    emoji_name: None,
                }],
            )
            .await
            .unwrap();
        assert_eq!(tags[0].emoji_id, None);
        assert_eq!(tags[1].emoji_id, Some(99));
        assert_eq!(tags[1].emoji_name, None);
        let requests = http.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "available_tags":[{"id":"7","name":"Help","moderated":false,"emoji_id":"99"}]
            })
        );
    }
}
