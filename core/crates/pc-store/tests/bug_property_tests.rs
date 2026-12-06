use pc_model::{GatewayEvent, Message};
use pc_store::{Change, ChangeHub, ConnectionState, MessageCache};
use serde_json::json;
use std::collections::HashSet;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn range(&mut self, lo: u64, hi: u64) -> u64 {
        lo + (self.next() % (hi - lo + 1))
    }
}

fn msg(id: u64, channel: u64, content: &str) -> Message {
    serde_json::from_value(json!({
        "id": id.to_string(),
        "channel_id": channel.to_string(),
        "author": {"id": "5", "username": "alice"},
        "content": content,
        "timestamp": "2026-11-09T10:00:00Z"
    }))
    .unwrap()
}

/// Property test for commit `371b3703` (reconcile message snapshots with gateway mutations & resets).
#[test]
fn prop_371b3703_message_cache_snapshot_reconciliation_and_bounds() {
    let mut rng = Rng(0x371B_3703);
    for _ in 0..80 {
        let max_ch = rng.range(1, 4) as usize;
        let max_per = rng.range(2, 12) as usize;
        let mut cache = MessageCache::new(max_ch, max_per);

        // Populate initial messages in channel 1
        for id in 1..=max_per as u64 {
            cache.insert(msg(id, 1, &format!("init-{id}")));
        }
        let ticket = cache.begin_snapshot(1);
        let stale_page: Vec<Message> = (1..=max_per as u64)
            .map(|id| msg(id, 1, &format!("stale-{id}")))
            .collect();

        let mut deleted = HashSet::new();
        let mut edited = HashSet::new();
        let mut invalidated = false;

        for step in 0..30 {
            let op = rng.range(0, 6);
            match op {
                0 => {
                    let id = rng.range(1, max_per as u64 + 4);
                    let ev = GatewayEvent::from_dispatch(
                        "MESSAGE_DELETE",
                        json!({"id": id.to_string(), "channel_id": "1"}),
                    )
                    .unwrap();
                    let _ = cache.apply(ev, None);
                    deleted.insert(id);
                    edited.remove(&id);
                }
                1 => {
                    let id = rng.range(1, max_per as u64);
                    if cache.get(1, id).is_some() {
                        let ev = GatewayEvent::from_dispatch(
                            "MESSAGE_UPDATE",
                            json!({"id": id.to_string(), "channel_id": "1", "content": format!("edited-{step}")}),
                        )
                        .unwrap();
                        let _ = cache.apply(ev, None);
                        edited.insert(id);
                    }
                }
                2 => {
                    let id = rng.range(1, max_per as u64 + 10);
                    let ev = GatewayEvent::from_dispatch(
                        "MESSAGE_CREATE",
                        serde_json::to_value(msg(id, 1, &format!("live-{step}"))).unwrap(),
                    )
                    .unwrap();
                    let _ = cache.apply(ev, None);
                    // Wait: if id was deleted earlier, a real Discord snowflake never recurs,
                    // so only track edited for non-deleted IDs.
                    if !deleted.contains(&id) {
                        edited.insert(id);
                    }
                }
                3 => {
                    // Touch another channel; may evict channel 1 if max_ch == 1
                    let other = rng.range(2, 6);
                    cache.insert(msg(1, other, "other"));
                    if max_ch == 1 {
                        invalidated = true;
                    }
                }
                4 if step == 25 && rng.range(0, 3) == 0 => {
                    cache.reset();
                    invalidated = true;
                }
                5 if step == 26 && rng.range(0, 3) == 0 => {
                    cache.forget_channel(1);
                    invalidated = true;
                }
                _ => {}
            }
            // Bounds invariant always holds for every channel.
            for ch in 1..=6 {
                assert!(cache.len(ch) <= max_per);
            }
        }

        // Snapshot which edited IDs are still retained in the window right before merge.
        // (`MessageCache` intentionally bounds `marks` to retained rows + tombstones.)
        let retained_edited: HashSet<u64> = edited
            .iter()
            .copied()
            .filter(|id| cache.get(1, *id).is_some())
            .collect();

        let merged = cache.merge_snapshot(ticket, stale_page, true);
        if invalidated {
            assert!(
                merged.is_empty(),
                "invalidated ticket must never merge stale snapshot"
            );
        } else {
            for m in &merged {
                assert!(
                    !deleted.contains(&m.id.0),
                    "stale snapshot must never resurrect deleted message {}",
                    m.id.0
                );
                if retained_edited.contains(&m.id.0) {
                    assert!(
                        !m.content.starts_with("stale-"),
                        "stale snapshot must never overwrite newer gateway edit for {}",
                        m.id.0
                    );
                }
            }
        }
    }
}

/// Property test for `ChangeHub` coalescing, reset precedence, and 256-ID overflow cap.
#[tokio::test]
async fn prop_change_hub_coalescing_and_bounds() {
    let mut rng = Rng(0xC4A4_6E01);
    for _ in 0..60 {
        let hub = ChangeHub::default();
        let mut saw_reset = false;
        let mut last_conn = None;
        let mut user_ids_after_reset = HashSet::new();
        let mut users_overflow = false;
        let mut any_users = false;

        for _ in 0..60 {
            match rng.range(0, 4) {
                0 => {
                    hub.push(Change::Reset);
                    saw_reset = true;
                    last_conn = None;
                    user_ids_after_reset.clear();
                    users_overflow = false;
                    any_users = false;
                }
                1 => {
                    let state = match rng.range(0, 4) {
                        0 => ConnectionState::Disconnected,
                        1 => ConnectionState::Connecting,
                        2 => ConnectionState::Connected,
                        3 => ConnectionState::Resuming,
                        _ => ConnectionState::Reconnecting,
                    };
                    hub.push(Change::Connection {
                        state: state.clone(),
                    });
                    last_conn = Some(state);
                }
                2 | 3 => {
                    let n = rng.range(1, 25);
                    let ids: Vec<u64> = (0..n).map(|_| rng.range(1, 400)).collect();
                    let all = rng.range(0, 19) == 0;
                    hub.push(Change::UsersChanged {
                        ids: ids.clone(),
                        all,
                    });
                    any_users = true;
                    if all {
                        users_overflow = true;
                        user_ids_after_reset.clear();
                    } else if !users_overflow {
                        for id in ids {
                            user_ids_after_reset.insert(id);
                            if user_ids_after_reset.len() > 256 {
                                users_overflow = true;
                                user_ids_after_reset.clear();
                                break;
                            }
                        }
                    }
                }
                _ => {
                    hub.push(Change::GuildListInvalidated);
                }
            }
        }
        let batch = hub.next().await.unwrap();
        if saw_reset {
            assert_eq!(batch.changes.first(), Some(&Change::Reset));
        }
        let conns: Vec<_> = batch
            .changes
            .iter()
            .filter_map(|c| match c {
                Change::Connection { state } => Some(state.clone()),
                _ => None,
            })
            .collect();
        if let Some(expected) = last_conn {
            assert_eq!(conns, vec![expected]);
        } else {
            assert!(conns.is_empty());
        }
        if any_users {
            let users_entry = batch
                .changes
                .iter()
                .find(|c| matches!(c, Change::UsersChanged { .. }))
                .expect("expected UsersChanged");
            if let Change::UsersChanged { ids, all } = users_entry {
                assert_eq!(*all, users_overflow);
                if users_overflow {
                    assert!(ids.is_empty());
                } else {
                    assert!(ids.len() <= 256);
                    assert_eq!(
                        ids.iter().copied().collect::<HashSet<_>>(),
                        user_ids_after_reset
                    );
                }
            }
        }
    }
}
