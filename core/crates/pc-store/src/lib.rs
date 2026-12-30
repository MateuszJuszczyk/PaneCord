use pc_model::Message;
use pc_model::locks::{LockRecover, RwLockRecover};
use std::sync::Mutex;
use tokio::sync::Notify;

mod cache;
pub use cache::{MessageCache, SnapshotTicket};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Resuming,
    Reconnecting,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Badge {
    pub channel_or_guild: u64,
    pub unread: bool,
    pub mentions: u32,
}
/// Message ops carry the merged wire model; `pc-ffi` projects it for the UI.
#[derive(Clone, Debug, PartialEq)]
pub enum MessageOp {
    Upsert {
        message: Box<Message>,
    },
    Remove {
        id: u64,
    },
    PendingResolved {
        nonce: String,
        message: Box<Message>,
    },
    PendingFailed {
        nonce: String,
        error: String,
    },
    WindowReplaced,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TypingUpdate {
    pub user: u64,
    pub active: bool,
}
/// A bounded message notification for the native notification center.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Notification {
    pub channel: u64,
    pub message: u64,
    pub guild: Option<u64>,
    pub author: u64,
    pub author_name: String,
    pub content: String,
    pub mentions_me: bool,
    /// By name, and not only as part of everyone or of a role.
    pub mentions_directly: bool,
    /// Pinged everyone or a role in a place the account muted, or whose pings it suppressed.
    pub is_quiet: bool,
    /// Whether the account’s guild and channel settings permit a desktop alert.
    pub desktop_eligible: bool,
    pub is_dm: bool,
}

/// One emoji burst somebody sent into a voice channel. The event is the whole message: a
/// burst is drawn once and forgotten, so nothing is stored on the account.
#[derive(Clone, Debug, PartialEq)]
pub struct VoiceChannelEffect {
    pub channel: u64,
    pub user: u64,
    /// A custom emoji's id, or nil for a unicode one.
    pub emoji_id: Option<u64>,
    /// A unicode emoji's name, or nil for a custom one.
    pub emoji_name: Option<String>,
    pub animation_type: u8,
    pub animation_id: u32,
    /// The soundboard sound the burst carried, if any.
    pub sound_id: Option<u64>,
    pub sound_volume: Option<f64>,
}

/// Activity for a post in the selected forum. Optional metadata comes from the dispatch.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ForumPostActivity {
    pub guild: u64,
    pub forum: u64,
    pub thread: u64,
    pub latest_message: Option<u64>,
    pub reply_count: Option<u64>,
    pub pinned: Option<bool>,
    pub archived: Option<bool>,
    pub removed: bool,
    pub visible: Option<bool>,
    pub may_insert: bool,
    pub needs_refresh: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Change {
    Reset,
    Connection {
        state: ConnectionState,
    },
    GuildListInvalidated,
    AccountInvalidated,
    UsersChanged {
        ids: Vec<u64>,
        all: bool,
    },
    ReadStatesChanged {
        ids: Vec<u64>,
        all: bool,
    },
    PrivateChannelsChanged,
    ChannelListInvalidated {
        guild: Option<u64>,
    },
    ChannelsChanged {
        guild: u64,
    },
    MembersChanged {
        guild: u64,
        complete: bool,
    },
    /// The selected channel's member list (opcode 14 slots) changed.
    MemberListChanged {
        guild: u64,
    },
    /// A guild's emoji or stickers changed, so a picker that cached the old list is stale.
    GuildEmojisChanged {
        guild: u64,
    },
    /// A guild's scheduled events changed, so a list read over REST is stale.
    ScheduledEventsChanged {
        guild: u64,
    },
    /// A direct-message call started, changed or ended. A private call has no guild, so
    /// nothing else in the batch would tell a listener to re-read it.
    CallsChanged,
    /// Somebody sent an emoji burst into a voice channel. The burst is drawn once, so the
    /// change carries it rather than pointing at stored state.
    VoiceChannelEffect {
        effect: VoiceChannelEffect,
    },
    Badges {
        entries: Vec<Badge>,
    },
    Messages {
        channel: u64,
        ops: Vec<MessageOp>,
    },
    Typing {
        channel: u64,
        users: Vec<u64>,
    },
    TypingState {
        channel: u64,
        generation: u64,
        updates: Vec<TypingUpdate>,
    },
    Notification {
        event: Notification,
    },
    TokenRefreshed {
        token: String,
    },
    SessionInvalid {
        reason: String,
    },
    AuthInvalid,
    ForumPostActivity {
        activity: ForumPostActivity,
    },
}
#[derive(Clone, Debug, PartialEq)]
pub struct ChangeBatch {
    pub epoch: u32,
    pub seq: u64,
    pub changes: Vec<Change>,
}
/// Cap on undelivered ops for one channel. Past it the pending ops collapse to
/// `WindowReplaced`, so a burst the consumer cannot keep up with costs one
/// window re-read instead of unbounded memory.
pub const MAX_PENDING_MESSAGE_OPS_PER_CHANNEL: usize = 512;
/// Cap on undelivered one-shot voice effects and forum activities in one batch.
const MAX_PENDING_PER_EVENT_CHANGES: usize = 64;

#[derive(Default)]
struct State {
    epoch: u32,
    seq: u64,
    pending: Vec<Change>,
    closed: bool,
}
#[derive(Default)]
pub struct ChangeHub {
    state: Mutex<State>,
    notify: Notify,
}
impl ChangeHub {
    pub fn push(&self, change: Change) {
        let mut s = self.state.lock_recover();
        if s.closed {
            return;
        }
        let read_states = matches!(&change, Change::ReadStatesChanged { .. });
        match change {
            Change::Reset => {
                s.pending.clear();
                s.pending.push(Change::Reset);
            }
            Change::Connection { .. } => {
                s.pending
                    .retain(|c| !matches!(c, Change::Connection { .. }));
                s.pending.push(change);
            }
            Change::GuildListInvalidated | Change::AccountInvalidated => {
                if !s.pending.contains(&change) {
                    s.pending.push(change);
                }
            }
            Change::UsersChanged { ids, all } | Change::ReadStatesChanged { ids, all } => {
                const LIMIT: usize = 256;
                if let Some(
                    Change::UsersChanged {
                        ids: old,
                        all: overflow,
                    }
                    | Change::ReadStatesChanged {
                        ids: old,
                        all: overflow,
                    },
                ) = s.pending.iter_mut().find(|c| {
                    if read_states {
                        matches!(c, Change::ReadStatesChanged { .. })
                    } else {
                        matches!(c, Change::UsersChanged { .. })
                    }
                }) {
                    if all {
                        *overflow = true;
                        old.clear();
                    }
                    if !*overflow {
                        for id in ids {
                            if !old.contains(&id) {
                                old.push(id);
                            }
                            if old.len() > LIMIT {
                                old.clear();
                                *overflow = true;
                                break;
                            }
                        }
                    }
                } else {
                    let mut unique = Vec::new();
                    let mut overflow = all;
                    if !overflow {
                        for id in ids {
                            if !unique.contains(&id) {
                                unique.push(id);
                            }
                            if unique.len() > LIMIT {
                                overflow = true;
                                break;
                            }
                        }
                    }
                    if overflow {
                        unique.clear();
                    }
                    s.pending.push(if read_states {
                        Change::ReadStatesChanged {
                            ids: unique,
                            all: overflow,
                        }
                    } else {
                        Change::UsersChanged {
                            ids: unique,
                            all: overflow,
                        }
                    });
                }
            }
            Change::PrivateChannelsChanged | Change::CallsChanged => {
                if !s.pending.contains(&change) {
                    s.pending.push(change);
                }
            }
            // A burst is drawn once, so two bursts are two changes and never merge.
            Change::VoiceChannelEffect { .. } => {
                if s.pending
                    .iter()
                    .filter(|c| matches!(c, Change::VoiceChannelEffect { .. }))
                    .count()
                    < MAX_PENDING_PER_EVENT_CHANGES
                {
                    s.pending.push(change);
                }
            }
            // Deliver post activity in dispatch order, including removals.
            Change::ForumPostActivity { .. } => {
                if s.pending
                    .iter()
                    .filter(|c| matches!(c, Change::ForumPostActivity { .. }))
                    .count()
                    < MAX_PENDING_PER_EVENT_CHANGES
                {
                    s.pending.push(change);
                }
            }
            Change::ChannelListInvalidated { .. }
            | Change::ChannelsChanged { .. }
            | Change::MembersChanged { .. }
            | Change::MemberListChanged { .. }
            | Change::GuildEmojisChanged { .. }
            | Change::ScheduledEventsChanged { .. } => {
                if !s.pending.contains(&change) {
                    s.pending.push(change);
                }
            }
            Change::Badges { entries } => {
                if let Some(Change::Badges { entries: old }) = s
                    .pending
                    .iter_mut()
                    .find(|c| matches!(c, Change::Badges { .. }))
                {
                    for b in entries {
                        if let Some(x) = old
                            .iter_mut()
                            .find(|x| x.channel_or_guild == b.channel_or_guild)
                        {
                            *x = b;
                        } else {
                            old.push(b);
                        }
                    }
                } else {
                    let mut merged: Vec<Badge> = Vec::new();
                    for b in entries {
                        if let Some(x) = merged
                            .iter_mut()
                            .find(|x| x.channel_or_guild == b.channel_or_guild)
                        {
                            *x = b;
                        } else {
                            merged.push(b);
                        }
                    }
                    s.pending.push(Change::Badges { entries: merged });
                }
            }
            Change::Messages { channel, ops } => {
                if let Some(Change::Messages { ops: old, .. }) = s
                    .pending
                    .iter_mut()
                    .find(|c| matches!(c, Change::Messages { channel: id, .. } if *id == channel))
                {
                    if old.as_slice() == [MessageOp::WindowReplaced] {
                        // Already collapsed: the coming re-read observes this op too.
                    } else if old.len() + ops.len() > MAX_PENDING_MESSAGE_OPS_PER_CHANNEL {
                        *old = vec![MessageOp::WindowReplaced];
                    } else {
                        old.extend(ops);
                    }
                } else if ops.len() > MAX_PENDING_MESSAGE_OPS_PER_CHANNEL {
                    s.pending.push(Change::Messages {
                        channel,
                        ops: vec![MessageOp::WindowReplaced],
                    });
                } else {
                    s.pending.push(Change::Messages { channel, ops });
                }
            }
            Change::TypingState { channel, generation, updates } => {
                if let Some(Change::TypingState { updates: old, .. }) = s.pending.iter_mut().find(|c| matches!(c, Change::TypingState { channel: id, generation: token, .. } if *id == channel && *token == generation)) {
                    for update in updates {
                        if let Some(existing) = old.iter_mut().find(|v| v.user == update.user) { *existing = update; }
                        else if old.len() < 256 { old.push(update); }
                    }
                } else {
                    let mut unique: Vec<TypingUpdate> = Vec::new();
                    for update in updates {
                        if let Some(existing) = unique.iter_mut().find(|v| v.user == update.user) { *existing = update; }
                        else if unique.len() < 256 { unique.push(update); }
                    }
                    s.pending.push(Change::TypingState { channel, generation, updates: unique });
                }
            }
            Change::Typing { channel, users } => {
                if let Some(Change::Typing { users: old, .. }) = s
                    .pending
                    .iter_mut()
                    .find(|c| matches!(c, Change::Typing { channel: id, .. } if *id == channel))
                {
                    for user in users {
                        if old.len() >= 256 {
                            break;
                        }
                        if !old.contains(&user) {
                            old.push(user);
                        }
                    }
                } else {
                    let mut unique = Vec::new();
                    for user in users {
                        if unique.len() >= 256 {
                            break;
                        }
                        if !unique.contains(&user) {
                            unique.push(user);
                        }
                    }
                    s.pending.push(Change::Typing {
                        channel,
                        users: unique,
                    });
                }
            }
            Change::Notification { .. } => {
                if s.pending
                    .iter()
                    .filter(|c| matches!(c, Change::Notification { .. }))
                    .count()
                    < 64
                {
                    s.pending.push(change);
                }
            }
            Change::TokenRefreshed { .. } => {
                s.pending
                    .retain(|c| !matches!(c, Change::TokenRefreshed { .. }));
                s.pending.push(change);
            }
            Change::SessionInvalid { .. } | Change::AuthInvalid => s.pending.push(change),
        }
        s.seq += 1;
        drop(s);
        self.notify.notify_one();
    }
    /// Discard undelivered pulses for a closed conversation.
    pub fn clear_typing(&self, channel: u64) {
        self.state.lock_recover().pending.retain(
            |change| !matches!(change, Change::Typing { channel: id, .. } | Change::TypingState { channel: id, .. } if *id == channel),
        );
    }
    /// Publish a new epoch and its snapshot under the same change-stream barrier.
    pub fn reset_epoch(&self, apply: impl FnOnce(u32, u64)) {
        let mut state = self.state.lock_recover();
        if state.closed {
            return;
        }
        state.epoch += 1;
        state.seq += 1;
        state.pending.clear();
        state.pending.push(Change::Reset);
        apply(state.epoch, state.seq);
        drop(state);
        self.notify.notify_one();
    }
    pub fn shutdown(&self) {
        self.state.lock_recover().closed = true;
        self.notify.notify_waiters();
    }
    pub async fn next(&self) -> Option<ChangeBatch> {
        loop {
            let notified = self.notify.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            {
                let mut s = self.state.lock_recover();
                if !s.pending.is_empty() {
                    return Some(ChangeBatch {
                        epoch: s.epoch,
                        seq: s.seq,
                        changes: std::mem::take(&mut s.pending),
                    });
                }
                if s.closed {
                    return None;
                }
            }
            notified.await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn coalesces_and_shuts_down() {
        let h = ChangeHub::default();
        h.push(Change::GuildListInvalidated);
        h.push(Change::Reset);
        h.push(Change::Connection {
            state: ConnectionState::Connecting,
        });
        h.push(Change::Connection {
            state: ConnectionState::Connected,
        });
        h.push(Change::GuildListInvalidated);
        h.push(Change::GuildListInvalidated);
        h.push(Change::ChannelListInvalidated { guild: None });
        h.push(Change::ChannelListInvalidated { guild: None });
        for unread in [false, true] {
            h.push(Change::Badges {
                entries: vec![Badge {
                    channel_or_guild: 1,
                    unread,
                    mentions: 0,
                }],
            });
        }
        for id in [1, 2] {
            h.push(Change::Messages {
                channel: 1,
                ops: vec![MessageOp::Remove { id }],
            });
            h.push(Change::Typing {
                channel: 1,
                users: vec![id],
            });
            h.push(Change::TokenRefreshed {
                token: id.to_string(),
            });
        }
        h.push(Change::SessionInvalid { reason: "x".into() });
        let b = h.next().await.unwrap();
        assert_eq!(b.epoch, 0);
        assert!(b.seq > 1);
        let seq = b.seq;
        assert_eq!(b.changes.len(), 9);
        assert!(matches!(b.changes[0], Change::Reset));
        assert!(b.changes.contains(&Change::Connection {
            state: ConnectionState::Connected
        }));
        assert!(b.changes.contains(&Change::Badges {
            entries: vec![Badge {
                channel_or_guild: 1,
                unread: true,
                mentions: 0
            }]
        }));
        assert!(b.changes.contains(&Change::Messages {
            channel: 1,
            ops: vec![MessageOp::Remove { id: 1 }, MessageOp::Remove { id: 2 }]
        }));
        assert!(b.changes.contains(&Change::Typing {
            channel: 1,
            users: vec![1, 2]
        }));
        assert!(
            b.changes
                .contains(&Change::TokenRefreshed { token: "2".into() })
        );
        h.push(Change::Reset);
        assert_eq!(h.next().await.unwrap().seq, seq + 1);
        h.shutdown();
        assert!(h.next().await.is_none());
    }
    #[tokio::test]
    async fn a_poisoned_state_lock_recovers_instead_of_cascading() {
        let hub = std::sync::Arc::new(ChangeHub::default());
        let poisoned = hub.clone();
        let thread = std::thread::spawn(move || {
            let _guard = poisoned.state.lock().unwrap();
            panic!("poison the hub state");
        });
        assert!(thread.join().is_err());
        hub.push(Change::GuildListInvalidated);
        let batch = hub.next().await.unwrap();
        assert_eq!(batch.changes, vec![Change::GuildListInvalidated]);
    }
    #[tokio::test]
    async fn wakes_waiter() {
        let h = std::sync::Arc::new(ChangeHub::default());
        let c = h.clone();
        let task = tokio::spawn(async move { c.next().await });
        tokio::task::yield_now().await;
        h.push(Change::Reset);
        assert!(task.await.unwrap().is_some());
    }
}

/// Atomic navigation projection. It is replaced only after the whole READY is validated.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct NavigationSnapshot {
    pub epoch: u32,
    pub seq: u64,
    pub user_id: Option<u64>,
    pub guilds: Vec<GuildSummary>,
    pub channels: Vec<ChannelSummary>,
    /// Guild roles from READY (id → name/color), used to resolve `<@&id>` mentions.
    pub roles: std::collections::BTreeMap<u64, RoleSummary>,
}
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct RoleSummary {
    pub name: String,
    /// 0xRRGGBB; 0 means "no color".
    pub color: u32,
}
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct GuildSummary {
    pub id: u64,
    pub name: String,
}
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct ChannelSummary {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub name: String,
    pub kind: u8,
}
#[derive(Default)]
struct NavigationInner {
    snapshot: NavigationSnapshot,
    /// Channel ID → non-empty name, so mention lookups are O(1).
    names: std::collections::HashMap<u64, String>,
}
impl NavigationInner {
    fn set(&mut self, snapshot: NavigationSnapshot) {
        self.names = snapshot
            .channels
            .iter()
            .filter(|c| !c.name.is_empty())
            .map(|c| (c.id, c.name.clone()))
            .collect();
        self.snapshot = snapshot;
    }
}
#[derive(Default)]
pub struct NavigationStore(std::sync::RwLock<NavigationInner>);
impl NavigationStore {
    pub fn snapshot(&self) -> NavigationSnapshot {
        self.0.read_recover().snapshot.clone()
    }
    /// Current READY epoch without cloning the projection.
    pub fn epoch(&self) -> u32 {
        self.0.read_recover().snapshot.epoch
    }
    /// Replaces the projection from a validated cache snapshot. No change is emitted.
    pub fn restore(&self, snapshot: NavigationSnapshot) {
        self.0.write_recover().set(snapshot);
    }
    pub fn user_id(&self) -> Option<u64> {
        self.0.read_recover().snapshot.user_id
    }
    pub fn channel_name(&self, id: u64) -> Option<String> {
        self.0.read_recover().names.get(&id).cloned()
    }
    pub fn role(&self, id: u64) -> Option<RoleSummary> {
        self.0.read_recover().snapshot.roles.get(&id).cloned()
    }
    pub fn apply_ready(
        &self,
        data: serde_json::Value,
        hub: &ChangeHub,
    ) -> Result<NavigationSnapshot, serde_json::Error> {
        self.apply_ready_ref(&data, hub)
    }
    /// Same as `apply_ready`, reading the payload in place so a caller can keep it.
    pub fn apply_ready_ref(
        &self,
        data: &serde_json::Value,
        hub: &ChangeHub,
    ) -> Result<NavigationSnapshot, serde_json::Error> {
        use pc_model::{Channel, Snowflake, User};
        use serde::Deserialize;
        #[derive(Deserialize)]
        struct Properties {
            #[serde(default)]
            name: String,
        }
        #[derive(Deserialize)]
        struct Role {
            id: Snowflake,
            #[serde(default)]
            name: String,
            #[serde(default)]
            color: u32,
        }
        #[derive(Deserialize)]
        struct ReadyGuild {
            id: Snowflake,
            #[serde(default)]
            name: String,
            properties: Option<Properties>,
            #[serde(default)]
            channels: Vec<Channel>,
            #[serde(default, deserialize_with = "pc_model::lenient::vec")]
            roles: Vec<Role>,
        }
        #[derive(Deserialize)]
        struct Ready {
            user: User,
            #[serde(default)]
            guilds: Vec<ReadyGuild>,
            #[serde(default)]
            private_channels: Vec<Channel>,
        }
        let ready = Ready::deserialize(data)?;
        let mut next = NavigationSnapshot {
            user_id: Some(ready.user.id.0),
            ..Default::default()
        };
        for guild in ready.guilds {
            for role in &guild.roles {
                next.roles.insert(
                    role.id.0,
                    RoleSummary {
                        name: role.name.clone(),
                        color: role.color,
                    },
                );
            }
            next.guilds.push(GuildSummary {
                id: guild.id.0,
                name: guild.properties.map(|p| p.name).unwrap_or(guild.name),
            });
            next.channels
                .extend(guild.channels.into_iter().map(|c| ChannelSummary {
                    id: c.id.0,
                    guild_id: Some(guild.id.0),
                    name: c.name.unwrap_or_default(),
                    kind: c.kind.into(),
                }));
        }
        next.channels
            .extend(ready.private_channels.into_iter().map(|c| ChannelSummary {
                id: c.id.0,
                guild_id: None,
                name: c.name.unwrap_or_default(),
                kind: c.kind.into(),
            }));
        hub.reset_epoch(|epoch, seq| {
            next.epoch = epoch;
            next.seq = seq;
            self.0.write_recover().set(next.clone());
        });
        Ok(next)
    }
}

#[cfg(test)]
mod navigation_tests {
    use super::*;
    use serde_json::json;
    #[tokio::test]
    async fn read_state_deltas_merge_overflow_and_reset() {
        let hub = ChangeHub::default();
        hub.push(Change::ReadStatesChanged {
            ids: vec![1, 1, 2],
            all: false,
        });
        hub.push(Change::ReadStatesChanged {
            ids: vec![2, 3],
            all: false,
        });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![Change::ReadStatesChanged {
                ids: vec![1, 2, 3],
                all: false
            }]
        );
        hub.push(Change::ReadStatesChanged {
            ids: (0..257).collect(),
            all: false,
        });
        hub.push(Change::ReadStatesChanged {
            ids: vec![300],
            all: false,
        });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![Change::ReadStatesChanged {
                ids: vec![],
                all: true
            }]
        );
        hub.push(Change::ReadStatesChanged {
            ids: vec![4],
            all: false,
        });
        hub.reset_epoch(|_, _| {});
        assert_eq!(hub.next().await.unwrap().changes, vec![Change::Reset]);
    }
    #[tokio::test]
    async fn account_deltas_coalesce_bound_and_reset() {
        let hub = ChangeHub::default();
        hub.push(Change::UsersChanged {
            ids: vec![1, 1, 2],
            all: false,
        });
        hub.push(Change::UsersChanged {
            ids: vec![2, 3],
            all: false,
        });
        hub.push(Change::PrivateChannelsChanged);
        hub.push(Change::PrivateChannelsChanged);
        let batch = hub.next().await.unwrap();
        assert_eq!(
            batch.changes,
            vec![
                Change::UsersChanged {
                    ids: vec![1, 2, 3],
                    all: false
                },
                Change::PrivateChannelsChanged
            ]
        );
        hub.push(Change::UsersChanged {
            ids: (0..257).collect(),
            all: false,
        });
        hub.push(Change::UsersChanged {
            ids: vec![999],
            all: false,
        });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![Change::UsersChanged {
                ids: vec![],
                all: true
            }]
        );
        hub.push(Change::PrivateChannelsChanged);
        hub.reset_epoch(|_, _| {});
        let reset = hub.next().await.unwrap();
        assert_eq!(reset.epoch, 1);
        assert_eq!(reset.changes, vec![Change::Reset]);
    }

    #[tokio::test]
    async fn an_emoji_change_is_pushed_once_per_guild() {
        let hub = ChangeHub::default();
        hub.push(Change::GuildEmojisChanged { guild: 1 });
        hub.push(Change::GuildEmojisChanged { guild: 1 });
        hub.push(Change::GuildEmojisChanged { guild: 2 });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![
                Change::GuildEmojisChanged { guild: 1 },
                Change::GuildEmojisChanged { guild: 2 },
            ]
        );
    }

    #[test]
    fn ready_is_atomic_and_replaces_previous_account() {
        let store = NavigationStore::default();
        let hub = ChangeHub::default();
        let first = store.apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","properties":{"name":"Guild"},"channels":[{"id":"3","type":99,"name":"future"}]}],"private_channels":[{"id":"4","type":1}]}), &hub).unwrap();
        assert_eq!(first.epoch, 1);
        assert_eq!(first.guilds[0].name, "Guild");
        assert_eq!(first.channels[0].kind, 99);
        assert_eq!(first.channels[1].guild_id, None);
        assert!(store.apply_ready(json!({"user":{}}), &hub).is_err());
        assert_eq!(store.snapshot(), first);
        let second = store.apply_ready(json!({"user":{"id":"5"}}), &hub).unwrap();
        assert_eq!(second.epoch, 2);
        assert_eq!(second.user_id, Some(5));
        assert!(second.channels.is_empty());
        assert_eq!(store.epoch(), 2);
    }

    #[test]
    fn channel_name_index_follows_ready_and_restore() {
        let store = NavigationStore::default();
        let hub = ChangeHub::default();
        store.apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[{"id":"3","type":0,"name":"general"},{"id":"4","type":0}]}]}), &hub).unwrap();
        assert_eq!(store.channel_name(3).as_deref(), Some("general"));
        assert_eq!(store.channel_name(4), None);
        assert_eq!(store.epoch(), 1);
        store.restore(NavigationSnapshot {
            epoch: 9,
            ..Default::default()
        });
        assert_eq!(store.channel_name(3), None);
        assert_eq!(store.epoch(), 9);
    }
}

#[cfg(test)]
mod typing_state_tests {
    use super::*;
    fn pulse(active: bool) -> Change {
        Change::TypingState {
            channel: 3,
            generation: 7,
            updates: vec![TypingUpdate { user: 2, active }],
        }
    }
    #[tokio::test]
    async fn final_user_state_preserves_interleaved_message_order() {
        for (events, expected) in [(vec![true, false], false), (vec![false, true], true)] {
            let hub = ChangeHub::default();
            hub.push(pulse(events[0]));
            hub.push(Change::Messages {
                channel: 3,
                ops: vec![],
            });
            hub.push(pulse(events[1]));
            let batch = hub.next().await.unwrap();
            assert!(batch.changes.contains(&pulse(expected)));
        }
    }
    #[tokio::test]
    async fn bounded_updates_can_stop_known_users_and_close_discards_state() {
        let hub = ChangeHub::default();
        hub.push(Change::TypingState {
            channel: 3,
            generation: 7,
            updates: (0..300)
                .map(|user| TypingUpdate { user, active: true })
                .collect(),
        });
        hub.push(Change::TypingState {
            channel: 3,
            generation: 7,
            updates: vec![TypingUpdate {
                user: 255,
                active: false,
            }],
        });
        let batch = hub.next().await.unwrap();
        let Change::TypingState { updates, .. } = &batch.changes[0] else {
            panic!("missing typing state")
        };
        assert_eq!(updates.len(), 256);
        assert!(!updates.iter().find(|v| v.user == 255).unwrap().active);
        hub.push(pulse(true));
        hub.clear_typing(3);
        hub.reset_epoch(|_, _| {});
        assert_eq!(hub.next().await.unwrap().changes, vec![Change::Reset]);
    }

    #[tokio::test]
    async fn notifications_are_bounded_and_preserved() {
        let hub = ChangeHub::default();
        for id in 0..100 {
            hub.push(Change::Notification {
                event: Notification {
                    channel: 1,
                    message: id,
                    guild: None,
                    author: 2,
                    author_name: "two".into(),
                    content: "hi".into(),
                    mentions_me: true,
                    mentions_directly: true,
                    is_quiet: false,
                    desktop_eligible: true,
                    is_dm: true,
                },
            });
        }
        let batch = hub.next().await.unwrap();
        assert_eq!(batch.changes.len(), 64);
        assert!(matches!(
            batch.changes.last(),
            Some(Change::Notification { event }) if event.message == 63
        ));
    }

    fn remove(id: u64) -> MessageOp {
        MessageOp::Remove { id }
    }

    #[tokio::test]
    async fn message_ops_collapse_to_window_replaced_past_the_cap() {
        let hub = ChangeHub::default();
        // Exactly at the cap the ops survive untouched.
        hub.push(Change::Messages {
            channel: 1,
            ops: (0..MAX_PENDING_MESSAGE_OPS_PER_CHANNEL as u64)
                .map(remove)
                .collect(),
        });
        hub.push(Change::Messages {
            channel: 2,
            ops: vec![remove(1)],
        });
        let batch = hub.next().await.unwrap();
        assert!(
            batch.changes.contains(&Change::Messages {
                channel: 1,
                ops: (0..MAX_PENDING_MESSAGE_OPS_PER_CHANNEL as u64)
                    .map(remove)
                    .collect(),
            })
        );
        // One more op past the cap collapses the channel, and later ops stay dropped.
        hub.push(Change::Messages {
            channel: 1,
            ops: (0..MAX_PENDING_MESSAGE_OPS_PER_CHANNEL as u64)
                .map(remove)
                .collect(),
        });
        hub.push(Change::Messages {
            channel: 1,
            ops: vec![remove(9_999)],
        });
        hub.push(Change::Messages {
            channel: 1,
            ops: (0..MAX_PENDING_MESSAGE_OPS_PER_CHANNEL as u64 + 1)
                .map(remove)
                .collect(),
        });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![Change::Messages {
                channel: 1,
                ops: vec![MessageOp::WindowReplaced],
            }]
        );
        // After delivery the channel accumulates normally again.
        hub.push(Change::Messages {
            channel: 1,
            ops: vec![remove(5)],
        });
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![Change::Messages {
                channel: 1,
                ops: vec![remove(5)],
            }]
        );
    }

    #[tokio::test]
    async fn voice_effects_and_forum_activity_are_bounded() {
        let hub = ChangeHub::default();
        for _ in 0..100 {
            hub.push(Change::VoiceChannelEffect {
                effect: VoiceChannelEffect {
                    channel: 1,
                    user: 2,
                    emoji_id: None,
                    emoji_name: Some("wave".into()),
                    animation_type: 0,
                    animation_id: 0,
                    sound_id: None,
                    sound_volume: None,
                },
            });
            hub.push(Change::ForumPostActivity {
                activity: ForumPostActivity {
                    guild: 1,
                    forum: 2,
                    thread: 3,
                    ..Default::default()
                },
            });
        }
        let batch = hub.next().await.unwrap();
        assert_eq!(
            batch
                .changes
                .iter()
                .filter(|c| matches!(c, Change::VoiceChannelEffect { .. }))
                .count(),
            64
        );
        assert_eq!(
            batch
                .changes
                .iter()
                .filter(|c| matches!(c, Change::ForumPostActivity { .. }))
                .count(),
            64
        );
    }
}
