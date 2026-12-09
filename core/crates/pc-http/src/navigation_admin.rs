//! Channel layout, forum post moderation and forum settings. See docs/navigation-admin.md.
use crate::{Error, HttpClient};
use serde_json::{Value, json};

/// Discord caps a server at 500 channels; one reorder never names more.
pub const MAX_CHANNEL_POSITIONS: usize = 500;
/// `PINNED`: the only thread flag an account may change, on a forum post.
pub const THREAD_PINNED: u64 = 1 << 1;
/// Forum channel flag: a post must carry at least one tag.
pub const FORUM_REQUIRE_TAG: u64 = 1 << 4;
/// The notification bits of a thread member's flags, and Discord's levels inside them.
pub const THREAD_NOTIFICATION_MASK: u64 = 0b1110;
pub const THREAD_ALL_MESSAGES: u64 = 1 << 1;
pub const THREAD_ONLY_MENTIONS: u64 = 1 << 2;
pub const THREAD_NO_MESSAGES: u64 = 1 << 3;

/// One channel's new place in the guild: its position and, when it moves, its category.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ChannelPosition {
    pub id: u64,
    pub position: u32,
    /// `None` leaves the category alone, `Some(None)` moves the channel out of any category.
    pub parent_id: Option<Option<u64>>,
    /// Make the channel's permissions match its new category.
    pub lock_permissions: Option<bool>,
}

/// A forum's default reaction: a custom emoji or a unicode one, never both.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ForumReaction {
    Custom(u64),
    Unicode(String),
}

/// The settings a forum channel keeps besides its name, tags and permissions.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ForumSettings {
    /// The guidelines shown above the post list.
    pub topic: Option<String>,
    pub default_reaction: Option<ForumReaction>,
    /// 0 latest activity, 1 creation date.
    pub default_sort_order: Option<u8>,
    /// 0 not set, 1 list, 2 gallery.
    pub default_layout: u8,
    pub require_tag: bool,
    /// Slowmode new posts start with, in seconds.
    pub default_thread_slowmode: u32,
}

/// What to change on the account's own membership of a thread.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ThreadMemberSettings {
    /// Complete flags, with the notification level already folded in.
    pub flags: Option<u64>,
    pub muted: Option<bool>,
    /// `Some((end_time, window_seconds))` mutes for a while; a window of -1 mutes for good.
    pub mute_window: Option<(Option<String>, i64)>,
}

fn id_string(value: &Value) -> Option<String> {
    value.as_str().map(str::to_owned)
}

impl ForumSettings {
    /// Reads the settings out of a channel object.
    pub fn from_channel(channel: &Value) -> Self {
        let reaction = channel
            .get("default_reaction_emoji")
            .filter(|value| value.is_object())
            .and_then(|emoji| {
                if let Some(id) = emoji.get("emoji_id").and_then(id_string) {
                    return id.parse().ok().map(ForumReaction::Custom);
                }
                emoji
                    .get("emoji_name")
                    .and_then(Value::as_str)
                    .filter(|name| !name.is_empty())
                    .map(|name| ForumReaction::Unicode(name.to_owned()))
            });
        Self {
            topic: channel
                .get("topic")
                .and_then(Value::as_str)
                .map(str::to_owned),
            default_reaction: reaction,
            default_sort_order: channel
                .get("default_sort_order")
                .and_then(Value::as_u64)
                .and_then(|value| u8::try_from(value).ok()),
            default_layout: channel
                .get("default_forum_layout")
                .and_then(Value::as_u64)
                .and_then(|value| u8::try_from(value).ok())
                .unwrap_or(0),
            require_tag: channel.get("flags").and_then(Value::as_u64).unwrap_or(0)
                & FORUM_REQUIRE_TAG
                != 0,
            default_thread_slowmode: channel
                .get("default_thread_rate_limit_per_user")
                .and_then(Value::as_u64)
                .and_then(|value| u32::try_from(value).ok())
                .unwrap_or(0),
        }
    }

    fn validate(&self) -> Result<(), Error> {
        if self
            .topic
            .as_ref()
            .is_some_and(|topic| topic.chars().count() > 4096)
            || self.default_sort_order.is_some_and(|value| value > 1)
            || self.default_layout > 2
            || self.default_thread_slowmode > 21_600
        {
            return Err(Error::InvalidChannelSettings);
        }
        match &self.default_reaction {
            Some(ForumReaction::Custom(0)) => Err(Error::InvalidChannelSettings),
            Some(ForumReaction::Unicode(name))
                if name.trim().is_empty() || name.chars().count() > 32 =>
            {
                Err(Error::InvalidChannelSettings)
            }
            _ => Ok(()),
        }
    }

    /// The `PATCH /channels/{id}` body. `flags` is the channel's current flags, so every bit
    /// but `REQUIRE_TAG` survives.
    fn body(&self, current_flags: u64) -> Value {
        let flags = if self.require_tag {
            current_flags | FORUM_REQUIRE_TAG
        } else {
            current_flags & !FORUM_REQUIRE_TAG
        };
        let reaction = match &self.default_reaction {
            None => Value::Null,
            Some(ForumReaction::Custom(id)) => {
                json!({"emoji_id": id.to_string(), "emoji_name": null})
            }
            Some(ForumReaction::Unicode(name)) => {
                json!({"emoji_id": null, "emoji_name": name.trim()})
            }
        };
        json!({
            "topic": self.topic.as_deref().filter(|topic| !topic.is_empty()),
            "default_reaction_emoji": reaction,
            "default_sort_order": self.default_sort_order,
            "default_forum_layout": self.default_layout,
            "default_thread_rate_limit_per_user": self.default_thread_slowmode,
            "flags": flags,
        })
    }
}

impl HttpClient {
    /// One thread the session has not listed: `GET /channels/{thread}`. Only a thread of
    /// `guild` is accepted, so a link cannot smuggle in another server's channel or a DM.
    pub async fn guild_thread(&self, guild: u64, thread: u64) -> Result<pc_model::Channel, Error> {
        crate::validate_id(guild)?;
        crate::validate_id(thread)?;
        let channel: pc_model::Channel = self
            .request("GET", format!("/channels/{thread}"), None)
            .await?;
        if channel.id.0 != thread
            || channel.guild_id.map(|id| id.0) != Some(guild)
            || !matches!(
                channel.kind,
                pc_model::ChannelType::AnnouncementThread
                    | pc_model::ChannelType::PublicThread
                    | pc_model::ChannelType::PrivateThread
            )
        {
            return Err(Error::InvalidChannelSettings);
        }
        Ok(channel)
    }

    /// Move channels and categories in one call: `PATCH /guilds/{guild}/channels`.
    pub async fn modify_guild_channel_positions(
        &self,
        guild: u64,
        positions: &[ChannelPosition],
    ) -> Result<(), Error> {
        crate::validate_id(guild)?;
        if positions.is_empty() || positions.len() > MAX_CHANNEL_POSITIONS {
            return Err(Error::InvalidChannelSettings);
        }
        let mut seen = std::collections::BTreeSet::new();
        let mut body = Vec::with_capacity(positions.len());
        for place in positions {
            crate::validate_id(place.id)?;
            if !seen.insert(place.id) || place.parent_id == Some(Some(place.id)) {
                return Err(Error::InvalidChannelSettings);
            }
            let mut entry = serde_json::Map::new();
            entry.insert("id".into(), place.id.to_string().into());
            entry.insert("position".into(), place.position.into());
            match place.parent_id {
                Some(Some(parent)) => {
                    crate::validate_id(parent)?;
                    entry.insert("parent_id".into(), parent.to_string().into());
                }
                Some(None) => {
                    entry.insert("parent_id".into(), Value::Null);
                }
                None => {}
            }
            if let Some(lock) = place.lock_permissions {
                entry.insert("lock_permissions".into(), lock.into());
            }
            body.push(Value::Object(entry));
        }
        let _: Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/channels"),
                Some(Value::Array(body).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Pin or unpin a forum post: `PATCH /channels/{thread}` with `flags`.
    pub async fn set_thread_pinned(&self, thread: u64, pinned: bool) -> Result<(), Error> {
        crate::validate_id(thread)?;
        let flags = if pinned { THREAD_PINNED } else { 0 };
        let _: Value = self
            .request(
                "PATCH",
                format!("/channels/{thread}"),
                Some(json!({ "flags": flags }).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Change the account's own notification level or mute of a thread it follows:
    /// `PATCH /channels/{thread}/thread-members/@me/settings` (unofficial user route).
    /// Returns the member's flags afterwards, when the response carries them.
    pub async fn update_thread_member_settings(
        &self,
        thread: u64,
        settings: &ThreadMemberSettings,
    ) -> Result<Option<u64>, Error> {
        crate::validate_id(thread)?;
        let mut body = serde_json::Map::new();
        if let Some(flags) = settings.flags {
            body.insert("flags".into(), flags.into());
        }
        if let Some(muted) = settings.muted {
            body.insert("muted".into(), muted.into());
        }
        if let Some((end, window)) = &settings.mute_window {
            if end
                .as_ref()
                .is_some_and(|end| end.is_empty() || end.chars().any(char::is_control))
            {
                return Err(Error::InvalidChannelSettings);
            }
            body.insert(
                "mute_config".into(),
                json!({"end_time": end, "selected_time_window": window}),
            );
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        let response: Value = self
            .request(
                "PATCH",
                format!("/channels/{thread}/thread-members/@me/settings"),
                Some(Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        Ok(response.get("flags").and_then(Value::as_u64))
    }

    /// A forum channel's settings, read fresh: `GET /channels/{channel}`.
    pub async fn forum_settings(&self, channel: u64) -> Result<ForumSettings, Error> {
        crate::validate_id(channel)?;
        let value: Value = self
            .request("GET", format!("/channels/{channel}"), None)
            .await?;
        Ok(ForumSettings::from_channel(&value))
    }

    /// Replace a forum channel's settings. The channel's current flags are read first so the
    /// `flags` write keeps every bit but `REQUIRE_TAG`.
    pub async fn set_forum_settings(
        &self,
        channel: u64,
        settings: &ForumSettings,
    ) -> Result<ForumSettings, Error> {
        crate::validate_id(channel)?;
        settings.validate()?;
        let current: Value = self
            .request("GET", format!("/channels/{channel}"), None)
            .await?;
        let flags = current.get("flags").and_then(Value::as_u64).unwrap_or(0);
        let saved: Value = self
            .request(
                "PATCH",
                format!("/channels/{channel}"),
                Some(settings.body(flags).to_string().into_bytes()),
            )
            .await?;
        Ok(ForumSettings::from_channel(&saved))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};

    fn body(fake: &crate::tests::Fake, index: usize) -> Value {
        let requests = fake.requests.lock().unwrap();
        serde_json::from_slice(requests[index].1.body.as_ref().unwrap()).unwrap()
    }

    #[tokio::test]
    async fn an_unlisted_thread_is_accepted_only_from_its_own_server() {
        let channel =
            |guild: &str, kind: u8| json!({"id":"7","guild_id":guild,"type":kind,"name":"t"});
        let (client, fake) = client(vec![
            response(200, channel("5", 12), &[]),
            response(200, channel("6", 11), &[]),
            response(200, channel("5", 0), &[]),
        ]);
        assert_eq!(client.guild_thread(5, 7).await.unwrap().id.0, 7);
        assert!(client.guild_thread(5, 7).await.is_err());
        assert!(client.guild_thread(5, 7).await.is_err());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/channels/7");
    }

    #[tokio::test]
    async fn channel_positions_patch_the_guild_channel_list() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client
            .modify_guild_channel_positions(
                5,
                &[
                    ChannelPosition {
                        id: 7,
                        position: 0,
                        parent_id: Some(Some(9)),
                        lock_permissions: Some(true),
                    },
                    ChannelPosition {
                        id: 8,
                        position: 1,
                        parent_id: Some(None),
                        lock_permissions: None,
                    },
                    ChannelPosition {
                        id: 9,
                        position: 2,
                        parent_id: None,
                        lock_permissions: None,
                    },
                ],
            )
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PATCH");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/5/channels"
            );
        }
        assert_eq!(
            body(&fake, 0),
            json!([
                {"id": "7", "position": 0, "parent_id": "9", "lock_permissions": true},
                {"id": "8", "position": 1, "parent_id": null},
                {"id": "9", "position": 2},
            ])
        );
    }

    #[tokio::test]
    async fn a_bad_channel_reorder_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        let place = |id, parent| ChannelPosition {
            id,
            position: 0,
            parent_id: parent,
            lock_permissions: None,
        };
        for bad in [
            vec![],
            vec![place(0, None)],
            vec![place(7, None), place(7, None)],
            vec![place(7, Some(Some(7)))],
            vec![place(7, Some(Some(0)))],
        ] {
            assert!(matches!(
                client.modify_guild_channel_positions(5, &bad).await,
                Err(Error::InvalidChannelSettings | Error::InvalidId)
            ));
        }
        assert!(matches!(
            client
                .modify_guild_channel_positions(0, &[place(7, None)])
                .await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn pinning_a_post_patches_only_the_pinned_flag() {
        let (client, fake) = client(vec![
            response(200, json!({"id": "3"}), &[]),
            response(200, json!({"id": "3"}), &[]),
        ]);
        client.set_thread_pinned(3, true).await.unwrap();
        client.set_thread_pinned(3, false).await.unwrap();
        assert_eq!(body(&fake, 0), json!({"flags": 2}));
        assert_eq!(body(&fake, 1), json!({"flags": 0}));
        assert!(matches!(
            client.set_thread_pinned(0, true).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn thread_member_settings_use_the_unofficial_user_route() {
        let (client, fake) = client(vec![response(200, json!({"flags": 5}), &[])]);
        let flags = client
            .update_thread_member_settings(
                3,
                &ThreadMemberSettings {
                    flags: Some(THREAD_ONLY_MENTIONS | 1),
                    muted: Some(true),
                    mute_window: Some((Some("2026-12-10T10:00:00+00:00".into()), 3600)),
                },
            )
            .await
            .unwrap();
        assert_eq!(flags, Some(5));
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PATCH");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/3/thread-members/@me/settings"
            );
        }
        assert_eq!(
            body(&fake, 0),
            json!({
                "flags": 5,
                "muted": true,
                "mute_config": {"end_time": "2026-12-10T10:00:00+00:00", "selected_time_window": 3600},
            })
        );
        assert!(matches!(
            client
                .update_thread_member_settings(3, &ThreadMemberSettings::default())
                .await,
            Err(Error::InvalidChannelSettings)
        ));
    }

    #[test]
    fn forum_settings_round_trip_through_the_channel_object() {
        let channel = json!({
            "topic": "Be kind",
            "default_reaction_emoji": {"emoji_id": "42", "emoji_name": null},
            "default_sort_order": 1,
            "default_forum_layout": 2,
            "default_thread_rate_limit_per_user": 30,
            "flags": (1u64 << 4) | (1 << 15),
        });
        let settings = ForumSettings::from_channel(&channel);
        assert_eq!(settings.topic.as_deref(), Some("Be kind"));
        assert_eq!(settings.default_reaction, Some(ForumReaction::Custom(42)));
        assert_eq!(settings.default_sort_order, Some(1));
        assert_eq!(settings.default_layout, 2);
        assert!(settings.require_tag);
        assert_eq!(settings.default_thread_slowmode, 30);
        // Clearing REQUIRE_TAG keeps the unrelated bit.
        let mut cleared = settings.clone();
        cleared.require_tag = false;
        assert_eq!(
            cleared.body((1 << 4) | (1 << 15))["flags"],
            json!(1u64 << 15)
        );
        assert_eq!(
            settings.body(0)["default_reaction_emoji"],
            json!({"emoji_id": "42", "emoji_name": null})
        );
    }

    #[tokio::test]
    async fn saving_forum_settings_reads_the_flags_before_the_patch() {
        let current = json!({"id": "3", "flags": 1u64 << 15});
        let (client, fake) = client(vec![
            response(200, current.clone(), &[]),
            response(
                200,
                json!({"id": "3", "topic": "Rules", "default_reaction_emoji": {"emoji_id": null, "emoji_name": "🔥"},
                       "default_sort_order": 0, "default_forum_layout": 1,
                       "default_thread_rate_limit_per_user": 5, "flags": (1u64 << 15) | (1 << 4)}),
                &[],
            ),
        ]);
        let saved = client
            .set_forum_settings(
                3,
                &ForumSettings {
                    topic: Some("Rules".into()),
                    default_reaction: Some(ForumReaction::Unicode("🔥".into())),
                    default_sort_order: Some(0),
                    default_layout: 1,
                    require_tag: true,
                    default_thread_slowmode: 5,
                },
            )
            .await
            .unwrap();
        assert!(saved.require_tag);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "GET");
            assert_eq!(requests[1].1.method, "PATCH");
        }
        assert_eq!(
            body(&fake, 1),
            json!({
                "topic": "Rules",
                "default_reaction_emoji": {"emoji_id": null, "emoji_name": "🔥"},
                "default_sort_order": 0,
                "default_forum_layout": 1,
                "default_thread_rate_limit_per_user": 5,
                "flags": (1u64 << 15) | (1 << 4),
            })
        );
    }

    #[tokio::test]
    async fn invalid_forum_settings_are_rejected_before_transport() {
        let (client, fake) = client(vec![]);
        for bad in [
            ForumSettings {
                default_layout: 3,
                ..ForumSettings::default()
            },
            ForumSettings {
                default_thread_slowmode: 21_601,
                ..ForumSettings::default()
            },
            ForumSettings {
                default_reaction: Some(ForumReaction::Custom(0)),
                ..ForumSettings::default()
            },
            ForumSettings {
                default_reaction: Some(ForumReaction::Unicode("  ".into())),
                ..ForumSettings::default()
            },
        ] {
            assert!(matches!(
                client.set_forum_settings(3, &bad).await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }
}
