use std::sync::Mutex;
use tokio::sync::Notify;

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
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MessageView {
    pub id: u64,
    pub channel_id: u64,
    pub author_id: u64,
    pub author_name: String,
    pub content: String,
    pub timestamp_ms: i64,
    pub edited: bool,
    pub nonce: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MessageOp {
    Upsert { message: MessageView },
    Remove { id: u64 },
    PendingResolved { nonce: String, message: MessageView },
    PendingFailed { nonce: String, error: String },
    WindowReplaced,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Change {
    Reset,
    Connection { state: ConnectionState },
    GuildListInvalidated,
    ChannelListInvalidated { guild: Option<u64> },
    Badges { entries: Vec<Badge> },
    Messages { channel: u64, ops: Vec<MessageOp> },
    Typing { channel: u64, users: Vec<u64> },
    TokenRefreshed { token: String },
    SessionInvalid { reason: String },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ChangeBatch {
    pub epoch: u32,
    pub seq: u64,
    pub changes: Vec<Change>,
}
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
        let mut s = self.state.lock().unwrap();
        if s.closed {
            return;
        }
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
            Change::GuildListInvalidated => {
                if !s.pending.contains(&change) {
                    s.pending.push(change);
                }
            }
            Change::ChannelListInvalidated { .. } => {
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
                    old.extend(ops);
                } else {
                    s.pending.push(Change::Messages { channel, ops });
                }
            }
            Change::Typing { channel, users } => {
                if let Some(Change::Typing { users: old, .. }) = s
                    .pending
                    .iter_mut()
                    .find(|c| matches!(c, Change::Typing { channel: id, .. } if *id == channel))
                {
                    *old = users;
                } else {
                    s.pending.push(Change::Typing { channel, users });
                }
            }
            Change::TokenRefreshed { .. } => {
                s.pending
                    .retain(|c| !matches!(c, Change::TokenRefreshed { .. }));
                s.pending.push(change);
            }
            Change::SessionInvalid { .. } => s.pending.push(change),
        }
        drop(s);
        self.notify.notify_one();
    }
    pub fn set_epoch(&self, n: u32) {
        self.state.lock().unwrap().epoch = n;
    }
    pub fn shutdown(&self) {
        self.state.lock().unwrap().closed = true;
        self.notify.notify_waiters();
    }
    pub async fn next(&self) -> Option<ChangeBatch> {
        loop {
            let notified = self.notify.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            {
                let mut s = self.state.lock().unwrap();
                if !s.pending.is_empty() {
                    s.seq += 1;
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
        h.set_epoch(4);
        let b = h.next().await.unwrap();
        assert_eq!((b.epoch, b.seq), (4, 1));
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
            users: vec![2]
        }));
        assert!(
            b.changes
                .contains(&Change::TokenRefreshed { token: "2".into() })
        );
        h.push(Change::Reset);
        assert_eq!(h.next().await.unwrap().seq, 2);
        h.shutdown();
        assert!(h.next().await.is_none());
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
