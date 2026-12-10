//! Role hierarchy, channel layout and thread moderation calls. See docs/navigation-admin.md.
use crate::*;

/// The signed-in account's place in one guild's role hierarchy.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildStandingView {
    pub guild_id: u64,
    pub owner_id: u64,
    /// Position of the account's highest role; `@everyone` alone is 0.
    pub highest_role_position: i64,
}

#[uniffi::export]
impl PaneClient {
    /// Ask Discord for one thread's participant list, or stop asking with `None`. The list
    /// arrives as `THREAD_MEMBER_LIST_UPDATE` and is read back with `thread_roster`. Only the
    /// selected server's threads are reachable, so it rides that server's subscription.
    pub fn watch_thread_roster(&self, thread: Option<u64>) {
        self.thread_roster.send_replace(thread);
    }

    /// Who owns each guild and how high the account's roles rank, so a menu can offer only
    /// the moderation Discord's role hierarchy would accept. Read from the gateway projection.
    pub fn guild_standing(&self) -> Vec<GuildStandingView> {
        self.account
            .current_user_guild_standing()
            .into_iter()
            .filter_map(|(guild, owner, highest)| {
                Some(GuildStandingView {
                    guild_id: guild.parse().ok()?,
                    owner_id: owner.parse().ok()?,
                    highest_role_position: highest,
                })
            })
            .collect()
    }
}

/// One channel's new place in the guild.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChannelPositionInput {
    pub id: u64,
    pub position: u32,
    /// Whether `parent_id` is part of the change. With `parent_id` absent it moves the
    /// channel out of its category.
    pub change_parent: bool,
    pub parent_id: Option<u64>,
    pub lock_permissions: Option<bool>,
}

/// A forum channel's settings besides its name, tags and permissions.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ForumSettingsRecord {
    /// The guidelines shown above the post list.
    pub guidelines: Option<String>,
    pub reaction_emoji_id: Option<u64>,
    pub reaction_emoji_name: Option<String>,
    /// 0 latest activity, 1 creation date; absent means Discord's default.
    pub default_sort_order: Option<u8>,
    /// 0 not set, 1 list, 2 gallery.
    pub default_layout: u8,
    pub require_tag: bool,
    pub default_thread_slowmode: u32,
}

impl From<pc_http::navigation_admin::ForumSettings> for ForumSettingsRecord {
    fn from(value: pc_http::navigation_admin::ForumSettings) -> Self {
        use pc_http::navigation_admin::ForumReaction;
        let (reaction_emoji_id, reaction_emoji_name) = match value.default_reaction {
            Some(ForumReaction::Custom(id)) => (Some(id), None),
            Some(ForumReaction::Unicode(name)) => (None, Some(name)),
            None => (None, None),
        };
        Self {
            guidelines: value.topic,
            reaction_emoji_id,
            reaction_emoji_name,
            default_sort_order: value.default_sort_order,
            default_layout: value.default_layout,
            require_tag: value.require_tag,
            default_thread_slowmode: value.default_thread_slowmode,
        }
    }
}

impl From<ForumSettingsRecord> for pc_http::navigation_admin::ForumSettings {
    fn from(value: ForumSettingsRecord) -> Self {
        use pc_http::navigation_admin::ForumReaction;
        Self {
            topic: value.guidelines,
            default_reaction: match (value.reaction_emoji_id, value.reaction_emoji_name) {
                (Some(id), _) => Some(ForumReaction::Custom(id)),
                (None, Some(name)) => Some(ForumReaction::Unicode(name)),
                (None, None) => None,
            },
            default_sort_order: value.default_sort_order,
            default_layout: value.default_layout,
            require_tag: value.require_tag,
            default_thread_slowmode: value.default_thread_slowmode,
        }
    }
}

/// What to change on the account's own membership of a thread.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ThreadMemberSettingsInput {
    pub flags: Option<u64>,
    pub muted: Option<bool>,
    pub mute_end_time: Option<String>,
    /// Seconds the mute lasts, or -1 for good. Absent leaves the mute window alone.
    pub mute_window_seconds: Option<i64>,
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// One thread of `guild` that has not been listed yet.
    pub async fn fetch_thread(&self, guild: u64, thread: u64) -> Result<AccountChannel, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_thread(guild, thread)
                .await
                .map(Into::into)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Move channels and categories in one call.
    pub async fn modify_guild_channel_positions(
        &self,
        guild: u64,
        positions: Vec<ChannelPositionInput>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let positions: Vec<_> = positions
            .into_iter()
            .map(|place| pc_http::navigation_admin::ChannelPosition {
                id: place.id,
                position: place.position,
                parent_id: place.change_parent.then_some(place.parent_id),
                lock_permissions: place.lock_permissions,
            })
            .collect();
        rt().spawn(async move {
            rest.modify_guild_channel_positions(guild, &positions)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Pin or unpin a forum post.
    pub async fn set_thread_pinned(&self, thread: u64, pinned: bool) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_thread_pinned(thread, pinned)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Change the account's notification level or mute for a thread it follows. Returns the
    /// member flags afterwards when Discord reports them.
    pub async fn update_thread_member_settings(
        &self,
        thread: u64,
        settings: ThreadMemberSettingsInput,
    ) -> Result<Option<u64>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let settings = pc_http::navigation_admin::ThreadMemberSettings {
            flags: settings.flags,
            muted: settings.muted,
            mute_window: settings
                .mute_window_seconds
                .map(|window| (settings.mute_end_time, window)),
        };
        rt().spawn(async move {
            rest.update_thread_member_settings(thread, &settings)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// A forum channel's settings, read fresh.
    pub async fn forum_settings(&self, channel: u64) -> Result<ForumSettingsRecord, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.forum_settings(channel)
                .await
                .map(Into::into)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Replace a forum channel's settings and return what Discord stored.
    pub async fn set_forum_settings(
        &self,
        channel: u64,
        settings: ForumSettingsRecord,
    ) -> Result<ForumSettingsRecord, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let settings = settings.into();
        rt().spawn(async move {
            rest.set_forum_settings(channel, &settings)
                .await
                .map(Into::into)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}
