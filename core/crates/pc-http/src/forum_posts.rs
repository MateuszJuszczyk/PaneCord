//! Bounded reads of forum or media channel posts.
use super::{Error, HttpClient, ListedThreadMember, RequestIdentity, ResponsePolicy};
use pc_model::{Channel, Message, Snowflake};
use serde::{Deserialize, Deserializer, de::DeserializeOwned};
use serde_json::Value;
use std::{cmp::Reverse, collections::HashSet};

pub const MAX_ACTIVE_FORUM_POSTS: u32 = 200;
const PAGE_SIZE: u32 = 25;
const MAX_FORUM_BYTES: usize = 512 * 1024;
const MAX_GUILD_BYTES: usize = 2 * 1024 * 1024;
const PINNED_THREAD: u64 = 1 << 1;
const OBFUSCATED_CHANNEL: u64 = 1 << 17;

#[derive(Debug)]
pub struct ActiveForumPage {
    pub threads: Vec<Channel>,
    pub next_offset: Option<u32>,
    pub pinned_thread_ids: Vec<u64>,
    pub starter_messages: Vec<Message>,
}

#[derive(Debug)]
pub struct ForumPostSummary {
    pub channel: Channel,
    pub pinned: Option<bool>,
}

#[derive(Deserialize)]
struct Response {
    threads: Vec<ForumPost>,
    #[serde(default, deserialize_with = "pc_model::lenient::vec")]
    members: Vec<ListedThreadMember>,
    #[serde(default)]
    has_more: bool,
    #[serde(default, deserialize_with = "decode_first_messages")]
    first_messages: Vec<Message>,
}

#[derive(Deserialize)]
struct ForumPost {
    #[serde(flatten)]
    channel: Channel,
    #[serde(default, deserialize_with = "decode_flags")]
    flags: Option<u64>,
}

impl ForumPost {
    fn flag(&self, flag: u64) -> Option<bool> {
        self.flags.map(|flags| flags & flag != 0)
    }

    fn validate_scope(&mut self, guild: u64, parent: u64) -> Result<(), Error> {
        let channel = &mut self.channel;
        if channel.id.0 == 0
            || channel.id.0 == parent
            || channel.id.0 == guild
            || channel.parent_id != Some(Snowflake(parent))
            || channel.guild_id.is_some_and(|id| id.0 != guild)
            || !matches!(u8::from(channel.kind), 10 | 11)
            || channel.name.as_ref().is_some_and(|name| name.len() > 512)
        {
            return Err(Error::InvalidResponse);
        }
        channel.guild_id = Some(Snowflake(guild));
        Ok(())
    }
}

fn decode_flags<'de, D: Deserializer<'de>>(value: D) -> Result<Option<u64>, D::Error> {
    u64::deserialize(value).map(Some)
}

fn decode_first_messages<'de, D: Deserializer<'de>>(value: D) -> Result<Vec<Message>, D::Error> {
    // The response body is already bounded. Only decode one search page's worth of previews,
    // and tolerate an unexpected shape for this optional field or any individual entry.
    let Value::Array(values) = Value::deserialize(value)? else {
        return Ok(Vec::new());
    };
    Ok(values
        .into_iter()
        .take(PAGE_SIZE as usize)
        .filter_map(|value| serde_json::from_value(value).ok())
        .collect())
}

impl HttpClient {
    /// Fetch current metadata for a single post under a verified forum parent.
    pub async fn forum_post(
        &self,
        guild: u64,
        parent: u64,
        thread: u64,
    ) -> Result<ForumPostSummary, Error> {
        if guild == 0
            || parent == 0
            || thread == 0
            || guild == parent
            || thread == guild
            || thread == parent
        {
            return Err(Error::InvalidId);
        }
        let mut post: ForumPost = self
            .forum_posts_request(format!("/channels/{thread}"), MAX_FORUM_BYTES)
            .await?;
        if post.channel.id.0 != thread || post.flag(OBFUSCATED_CHANNEL) == Some(true) {
            return Err(Error::InvalidResponse);
        }
        post.validate_scope(guild, parent)?;
        Ok(ForumPostSummary {
            pinned: post.flag(PINNED_THREAD),
            channel: post.channel,
        })
    }

    /// Fetch one page for a verified forum parent. A service without the per-forum search
    /// route can supply only the first page via the documented guild active-thread route.
    pub async fn active_forum_posts(
        &self,
        guild: u64,
        parent: u64,
        offset: u32,
    ) -> Result<ActiveForumPage, Error> {
        if guild == 0 || parent == 0 || guild == parent {
            return Err(Error::InvalidId);
        }
        if offset >= MAX_ACTIVE_FORUM_POSTS {
            return Err(Error::InvalidSearchOffset);
        }
        let limit = PAGE_SIZE.min(MAX_ACTIVE_FORUM_POSTS - offset);
        let path = format!(
            "/channels/{parent}/threads/search?archived=false&sort_by=last_message_time&sort_order=desc&limit={limit}&offset={offset}"
        );
        let (response, fallback) = match self
            .forum_posts_request::<Response>(path, MAX_FORUM_BYTES)
            .await
        {
            Ok(response) => {
                if response.threads.len() > limit as usize {
                    return Err(Error::InvalidResponse);
                }
                (response, false)
            }
            Err(error) if offset == 0 && search_unavailable(&error) => (
                self.forum_posts_request(
                    format!("/guilds/{guild}/threads/active"),
                    MAX_GUILD_BYTES,
                )
                .await?,
                true,
            ),
            Err(error) => return Err(error),
        };

        let Response {
            threads: wire_posts,
            members,
            has_more,
            first_messages,
        } = response;
        let consumed = wire_posts.len() as u32;
        let mut posts: Vec<_> = wire_posts
            .into_iter()
            .filter(|post| {
                post.flag(OBFUSCATED_CHANNEL) != Some(true)
                    && (!fallback || post.channel.parent_id == Some(Snowflake(parent)))
            })
            .collect();
        for post in &mut posts {
            post.validate_scope(guild, parent)?;
            if post
                .channel
                .thread_metadata
                .as_ref()
                .and_then(|meta| meta.archived)
                == Some(true)
            {
                return Err(Error::InvalidResponse);
            }
        }
        let mut seen = HashSet::new();
        posts.retain(|post| seen.insert(post.channel.id));
        if fallback {
            posts.sort_unstable_by_key(|ForumPost { channel: post, .. }| {
                Reverse((
                    post.last_message_id
                        .map_or(post.id.0, |id| id.0.max(post.id.0)),
                    post.id.0,
                ))
            });
            posts.truncate(MAX_ACTIVE_FORUM_POSTS as usize);
        }
        let pinned_thread_ids = posts
            .iter()
            .filter(|post| post.flag(PINNED_THREAD) == Some(true))
            .map(|post| post.channel.id.0)
            .collect();
        let mut threads: Vec<_> = posts.into_iter().map(|post| post.channel).collect();
        super::attach_listed_thread_members(threads.iter_mut(), members);

        let mut starter_messages = Vec::new();
        if !fallback {
            let mut remaining: HashSet<_> = threads.iter().map(|thread| thread.id).collect();
            for mut message in first_messages {
                // A forum starter shares the ID of the thread it created.
                if message.id == message.channel_id
                    && message.guild_id.is_none_or(|id| id.0 == guild)
                    && remaining.remove(&message.id)
                {
                    message.guild_id = Some(Snowflake(guild));
                    starter_messages.push(message);
                }
            }
        }

        // Search cursors count wire rows, including ones hidden or deduplicated locally.
        let next_offset = (!fallback && has_more && consumed > 0)
            .then(|| offset + consumed)
            .filter(|next| *next < MAX_ACTIVE_FORUM_POSTS);
        Ok(ActiveForumPage {
            threads,
            next_offset,
            pinned_thread_ids,
            starter_messages,
        })
    }

    async fn forum_posts_request<T: DeserializeOwned>(
        &self,
        path: String,
        max_bytes: usize,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(
            "GET",
            path,
            None,
            "application/json",
            ResponsePolicy::BoundedOnce(max_bytes),
            RequestIdentity::Account(None),
            None,
        )
        .await
    }
}

fn search_unavailable(error: &Error) -> bool {
    matches!(
        error,
        Error::InvalidResponse
            | Error::Http {
                status: 404,
                code: None | Some(0),
                ..
            }
            | Error::Http {
                status: 405 | 501,
                ..
            }
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use pc_transport::TransportError;
    use serde_json::{Value, json};

    fn post(id: u64) -> Value {
        json!({"id": id.to_string(), "type": 11, "parent_id": "20", "name": "Post"})
    }

    fn message(id: u64, channel: u64, content: &str) -> Value {
        json!({
            "id": id.to_string(),
            "channel_id": channel.to_string(),
            "author": {"id": "1", "username": "author"},
            "timestamp": "2026-01-01T00:00:00Z",
            "content": content,
        })
    }

    #[tokio::test]
    async fn forum_post_preserves_archive_state_count_and_pin_presence() {
        let mut archived = post(31);
        archived["type"] = json!(10);
        archived["last_message_id"] = json!("90");
        archived["message_count"] = json!(0);
        archived["thread_metadata"] = json!({"archived": true});
        let mut unpinned = post(31);
        unpinned["guild_id"] = json!("10");
        unpinned["flags"] = json!(0);
        unpinned["message_count"] = json!(523);
        unpinned["thread_metadata"] = json!({"archived": false});
        let mut pinned = post(31);
        pinned["flags"] = json!(PINNED_THREAD);
        let (client, http) = client(vec![
            response(200, archived, &[]),
            response(200, unpinned, &[]),
            response(200, pinned, &[]),
        ]);

        let archived = client.forum_post(10, 20, 31).await.unwrap();
        assert_eq!(archived.channel.id, Snowflake(31));
        assert_eq!(archived.channel.guild_id, Some(Snowflake(10)));
        assert_eq!(archived.channel.parent_id, Some(Snowflake(20)));
        assert_eq!(archived.channel.last_message_id, Some(Snowflake(90)));
        assert_eq!(archived.channel.message_count, Some(0));
        assert_eq!(
            archived.channel.thread_metadata.unwrap().archived,
            Some(true)
        );
        assert_eq!(archived.pinned, None);

        let unpinned = client.forum_post(10, 20, 31).await.unwrap();
        assert_eq!(unpinned.channel.message_count, Some(523));
        assert_eq!(
            unpinned.channel.thread_metadata.unwrap().archived,
            Some(false)
        );
        assert_eq!(unpinned.pinned, Some(false));

        let pinned = client.forum_post(10, 20, 31).await.unwrap();
        assert_eq!(pinned.channel.message_count, None);
        assert_eq!(pinned.pinned, Some(true));

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        for (_, request) in requests.iter() {
            assert_eq!(request.method, "GET");
            assert!(request.url.ends_with("/channels/31"));
            assert_eq!(request.response_limit, Some(MAX_FORUM_BYTES as u32));
            assert!(request.body.is_none());
            assert!(request.headers.iter().any(|header| {
                header.name == "Authorization" && header.value == "secret-token"
            }));
        }
    }

    #[tokio::test]
    async fn forum_post_rejects_invalid_scope_and_hidden_channels() {
        let (fixture, http) = client(vec![]);
        for (guild, parent, thread) in [
            (0, 20, 31),
            (10, 0, 31),
            (10, 20, 0),
            (10, 10, 31),
            (10, 20, 10),
            (10, 20, 20),
        ] {
            assert!(matches!(
                fixture.forum_post(guild, parent, thread).await,
                Err(Error::InvalidId)
            ));
        }
        assert!(http.requests.lock().unwrap().is_empty());

        for (field, invalid) in [
            ("id", json!("32")),
            ("guild_id", json!("999")),
            ("parent_id", json!("21")),
            ("parent_id", Value::Null),
            ("type", json!(12)),
            ("flags", json!(OBFUSCATED_CHANNEL | PINNED_THREAD)),
        ] {
            let mut out_of_scope = post(31);
            out_of_scope[field] = invalid;
            let (client, http) = client(vec![response(200, out_of_scope, &[])]);
            assert!(matches!(
                client.forum_post(10, 20, 31).await,
                Err(Error::InvalidResponse)
            ));
            assert_eq!(http.requests.lock().unwrap().len(), 1);
        }
    }

    #[tokio::test]
    async fn forum_post_caps_response_and_surfaces_rate_limit_without_retrying() {
        let mut oversized = post(31);
        oversized["ignored"] = json!("x".repeat(MAX_FORUM_BYTES));
        let (client, http) = client(vec![
            response(200, oversized, &[]),
            response(429, json!({"retry_after": 2.0}), &[]),
        ]);
        assert!(matches!(
            client.forum_post(10, 20, 31).await,
            Err(Error::ResponseTooLarge)
        ));
        assert!(matches!(
            client.forum_post(10, 20, 31).await,
            Err(Error::RateLimited {
                retry_after_ms: 2000,
                ..
            })
        ));
        assert_eq!(http.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn search_counts_wire_rows_and_preserves_membership() {
        let mut nested = post(31);
        nested["flags"] = json!(PINNED_THREAD);
        nested["last_message_id"] = json!("90");
        nested["message_count"] = json!(0);
        nested["member"] = json!({"user_id": "1", "flags": 2});
        let mut obfuscated = post(32);
        obfuscated["flags"] = json!(OBFUSCATED_CHANNEL | PINNED_THREAD);
        let (client, http) = client(vec![
            response(
                200,
                json!({
                    "threads": [nested.clone(), nested, obfuscated, post(33)],
                    "members": [{"id": "31", "flags": 8}, {"id": "33", "user_id": "1", "flags": 4}],
                    "has_more": true,
                }),
                &[],
            ),
            response(200, json!({"threads": [], "has_more": true}), &[]),
        ]);
        let first = client.active_forum_posts(10, 20, 0).await.unwrap();
        assert_eq!(first.next_offset, Some(4));
        assert_eq!(first.pinned_thread_ids, [31]);
        assert!(first.starter_messages.is_empty());
        assert_eq!(
            first
                .threads
                .iter()
                .map(|post| post.id.0)
                .collect::<Vec<_>>(),
            [31, 33]
        );
        let [first_post, second_post] = first.threads.as_slice() else {
            panic!("expected two posts")
        };
        assert_eq!(first_post.guild_id, Some(Snowflake(10)));
        assert_eq!(first_post.last_message_id, Some(Snowflake(90)));
        assert_eq!(first_post.message_count, Some(0));
        assert_eq!(
            first_post.member.as_ref().and_then(|member| member.flags),
            Some(2)
        );
        assert_eq!(
            second_post.member.as_ref().and_then(|member| member.flags),
            Some(4)
        );
        let last = client.active_forum_posts(10, 20, 4).await.unwrap();
        assert!(last.threads.is_empty());
        assert_eq!(last.next_offset, None);

        let requests = http.requests.lock().unwrap();
        for (request, offset) in requests.iter().map(|(_, request)| request).zip([0, 4]) {
            assert_eq!(request.method, "GET");
            assert!(request.url.ends_with(&format!(
                "/channels/20/threads/search?archived=false&sort_by=last_message_time&sort_order=desc&limit=25&offset={offset}"
            )));
            assert!(
                request
                    .headers
                    .iter()
                    .any(|header| header.name == "Authorization" && header.value == "secret-token")
            );
        }
        assert_eq!(requests.len(), 2);
    }

    #[tokio::test]
    async fn search_keeps_only_one_actual_starter_per_visible_post_in_scope() {
        let mut hidden = post(32);
        hidden["flags"] = json!(OBFUSCATED_CHANNEL);
        let mut foreign_guild = message(31, 31, "foreign guild");
        foreign_guild["guild_id"] = json!("99");
        let (client, http) = client(vec![response(
            200,
            json!({
                "threads": [post(31), hidden, post(33)],
                "first_messages": [
                    {"id": "31", "channel_id": "31"},
                    foreign_guild,
                    message(31, 33, "wrong channel"),
                    message(91, 33, "later reply"),
                    message(32, 32, "hidden post"),
                    message(34, 34, "unlisted post"),
                    message(31, 31, "first valid starter"),
                    message(31, 31, "duplicate"),
                    message(33, 33, "another starter"),
                ],
            }),
            &[],
        )]);
        let page = client.active_forum_posts(10, 20, 0).await.unwrap();
        assert_eq!(page.threads.len(), 2);
        let [first, second] = page.starter_messages.as_slice() else {
            panic!("expected two scoped starters");
        };
        assert_eq!(first.id, Snowflake(31));
        assert_eq!(first.channel_id, first.id);
        assert_eq!(first.guild_id, Some(Snowflake(10)));
        assert_eq!(first.content, "first valid starter");
        assert_eq!(second.id, Snowflake(33));
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn search_keeps_threads_when_starters_have_a_wrong_shape_or_exceed_the_cap() {
        let mut oversized = vec![Value::Null; PAGE_SIZE as usize];
        oversized.push(message(31, 31, "past the preview cap"));
        let (client, http) = client(vec![
            response(
                200,
                json!({"threads": [post(31)], "first_messages": {"31": message(31, 31, "object")}}),
                &[],
            ),
            response(
                200,
                json!({"threads": [post(31)], "first_messages": oversized}),
                &[],
            ),
        ]);
        for offset in [0, 25] {
            let page = client.active_forum_posts(10, 20, offset).await.unwrap();
            assert_eq!(page.threads[0].id, Snowflake(31));
            assert!(page.starter_messages.is_empty());
        }
        assert_eq!(http.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn unsupported_first_page_falls_back_to_bounded_guild_posts() {
        for (status, body) in [
            (404, json!({"code": 0})),
            (405, json!({})),
            (501, json!({})),
            (200, json!({"not_threads": []})),
        ] {
            let mut rows: Vec<_> = (30..235).map(post).collect();
            rows[0]["last_message_id"] = json!("300");
            rows[0]["flags"] = json!(PINNED_THREAD);
            rows[1]["flags"] = json!(PINNED_THREAD);
            let mut elsewhere = post(255);
            elsewhere["parent_id"] = json!("21");
            elsewhere["flags"] = json!(PINNED_THREAD);
            rows.push(elsewhere);
            let (client, http) = client(vec![
                response(status, body, &[]),
                response(
                    200,
                    json!({"threads": rows, "members": [{"id": "30", "user_id": "1"}]}),
                    &[],
                ),
            ]);
            let page = client.active_forum_posts(10, 20, 0).await.unwrap();
            assert_eq!(page.next_offset, None);
            assert_eq!(page.threads.len(), MAX_ACTIVE_FORUM_POSTS as usize);
            assert_eq!(page.threads[0].id.0, 30);
            assert!(page.threads[0].member.is_some());
            assert_eq!(page.threads[1].id.0, 234);
            assert_eq!(page.pinned_thread_ids, [30]);
            assert!(page.starter_messages.is_empty());
            let requests = http.requests.lock().unwrap();
            assert_eq!(requests.len(), 2);
            assert!(requests[1].1.url.ends_with("/guilds/10/threads/active"));
            assert_eq!(requests[1].1.response_limit, Some(MAX_GUILD_BYTES as u32));
        }
    }

    #[tokio::test]
    async fn errors_do_not_fall_back_on_later_pages_or_on_permission_and_transport_failures() {
        for (offset, status, code) in [
            (0, 403, 50013),
            (0, 404, 10003),
            (0, 429, 0),
            (4, 404, 0),
            (4, 200, 0),
        ] {
            let (client, http) = client(vec![response(
                status,
                json!({"code": code, "retry_after": 2.0}),
                &[],
            )]);
            let error = client.active_forum_posts(10, 20, offset).await.unwrap_err();
            match status {
                429 => assert!(matches!(
                    error,
                    Error::RateLimited {
                        retry_after_ms: 2000,
                        ..
                    }
                )),
                200 => assert!(matches!(error, Error::InvalidResponse)),
                _ => {
                    assert!(matches!(error, Error::Http { status: actual, .. } if actual == status))
                }
            }
            assert_eq!(http.requests.lock().unwrap().len(), 1);
        }
        let (client, http) = client(vec![Err(TransportError::Timeout)]);
        assert!(matches!(
            client.active_forum_posts(10, 20, 0).await,
            Err(Error::Transport)
        ));
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn search_rejects_foreign_or_archived_rows_and_caps_the_cursor_and_body() {
        for (field, invalid) in [
            ("guild_id", json!("999")),
            ("parent_id", json!("21")),
            ("type", json!(12)),
            ("thread_metadata", json!({"archived": true})),
        ] {
            let mut wrong = post(30);
            wrong[field] = invalid;
            let (client, http) = client(vec![response(200, json!({"threads": [wrong]}), &[])]);
            assert!(matches!(
                client.active_forum_posts(10, 20, 0).await,
                Err(Error::InvalidResponse)
            ));
            assert_eq!(http.requests.lock().unwrap().len(), 1);
        }
        let (client, http) = client(vec![
            response(200, json!({"threads": [post(31)], "has_more": true}), &[]),
            response(
                200,
                json!({"threads": [post(32), post(33)], "has_more": false}),
                &[],
            ),
            response(
                200,
                json!({"threads": [], "global": true, "ignored": "x".repeat(MAX_FORUM_BYTES)}),
                &[
                    ("x-ratelimit-remaining", "0"),
                    ("x-ratelimit-reset-after", "30"),
                ],
            ),
            response(200, json!({"threads": []}), &[]),
        ]);
        assert!(matches!(
            client
                .active_forum_posts(10, 20, MAX_ACTIVE_FORUM_POSTS)
                .await,
            Err(Error::InvalidSearchOffset)
        ));
        assert!(matches!(
            client.active_forum_posts(10, 10, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(http.requests.lock().unwrap().is_empty());
        let last = client
            .active_forum_posts(10, 20, MAX_ACTIVE_FORUM_POSTS - 1)
            .await
            .unwrap();
        assert_eq!(last.next_offset, None);
        assert!(
            http.requests.lock().unwrap()[0]
                .1
                .url
                .ends_with("limit=1&offset=199")
        );
        assert!(matches!(
            client
                .active_forum_posts(10, 20, MAX_ACTIVE_FORUM_POSTS - 1)
                .await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.active_forum_posts(10, 20, 0).await,
            Err(Error::ResponseTooLarge)
        ));
        assert!(matches!(
            client.active_forum_posts(10, 20, 0).await,
            Err(Error::RateLimited { .. })
        ));
        assert_eq!(http.requests.lock().unwrap().len(), 3);
        assert!(client.active_forum_posts(10, 21, 0).await.is_ok());
        assert_eq!(http.requests.lock().unwrap().len(), 4);
    }
}
