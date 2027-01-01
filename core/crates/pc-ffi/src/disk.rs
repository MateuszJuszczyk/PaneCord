//! Ordered, best-effort writes to the SQLite cache on one dedicated thread, so the
//! gateway loop and history requests never wait on disk I/O or READY serialization.
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
    mpsc,
};

use pc_model::locks::LockRecover;

use crate::diagnostics::Diagnostics;

/// Queued work beyond this is dropped: the cache is disposable and a busy disk must not
/// grow memory without bound.
const QUEUE: usize = 256;

pub(crate) enum DiskOp {
    Messages {
        channel: u64,
        upserts: Vec<(u64, String)>,
        removes: Vec<u64>,
    },
    /// READY is serialized on the writer thread, after the projection has used it.
    /// `owner` is the account token hash the cache write must be stamped with, in the
    /// same transaction as the snapshots themselves.
    Ready {
        owner: String,
        account: serde_json::Value,
        navigation: Box<pc_store::NavigationSnapshot>,
    },
    ClearContent {
        done: mpsc::Sender<Result<(), String>>,
    },
    /// Drain prior work, optionally clear, report the result and exit.
    Finish {
        clear: bool,
        done: mpsc::Sender<Result<(), String>>,
    },
    #[cfg(test)]
    Flush { done: mpsc::Sender<()> },
}

#[derive(Clone)]
pub(crate) struct DiskWriter {
    queue: mpsc::SyncSender<DiskOp>,
    /// Set at shutdown before the final clear: new writes are refused from then on, so
    /// nothing can land after the clear that ends the session.
    sealed: Arc<std::sync::Mutex<bool>>,
    /// False when this session's cache was disabled (owner change failed): reads and
    /// writes for the session stay off instead of touching a database whose owner is
    /// uncertain. Clears still run.
    enabled: Arc<AtomicBool>,
    diag: Arc<Diagnostics>,
}

impl DiskWriter {
    pub(crate) fn start(
        cache: Arc<pc_cache::CacheStore>,
        enabled: Arc<AtomicBool>,
        diag: Arc<Diagnostics>,
    ) -> Self {
        let (queue, ops) = mpsc::sync_channel(QUEUE);
        let sealed = Arc::new(std::sync::Mutex::new(false));
        let writer_diag = diag.clone();
        let spawned = std::thread::Builder::new()
            .name("panecord-cache".into())
            .spawn(move || {
                // Ends when the last sender (the owning client) is dropped.
                while let Ok(op) = ops.recv() {
                    let finished = matches!(op, DiskOp::Finish { .. });
                    apply(&cache, op, &writer_diag);
                    if finished {
                        break;
                    }
                }
            });
        if spawned.is_err() {
            // Without a writer thread every send fails and writes are skipped.
            let (queue, _) = mpsc::sync_channel(0);
            return Self {
                queue,
                sealed,
                enabled,
                diag,
            };
        }
        Self {
            queue,
            sealed,
            enabled,
            diag,
        }
    }

    /// Refuses every later write. Queued writes are still drained by the thread; the
    /// clear that follows is ordered behind them.
    pub(crate) fn seal(&self) {
        *self.sealed.lock_recover() = true;
    }

    /// Never waits for disk or queue capacity. Seal and admission are serialized.
    pub(crate) fn submit(&self, op: DiskOp) {
        let sealed = self.sealed.lock_recover();
        if *sealed {
            return;
        }
        if !self.enabled.load(Ordering::SeqCst) {
            return;
        }
        if self.queue.try_send(op).is_err() {
            self.diag.record("cache", "write_dropped");
        }
    }

    /// Order manual clearing behind admitted writes without closing the session.
    pub(crate) fn clear_content(&self) -> Result<(), String> {
        let (done, wait) = mpsc::channel();
        self.queue
            .send(DiskOp::ClearContent { done })
            .map_err(|_| "cache writer stopped".to_owned())?;
        wait.recv()
            .map_err(|_| "cache clear did not finish".to_owned())?
    }

    /// Wait for all admitted writes and optional account cleanup.
    /// Blocking; call off async workers.
    pub(crate) fn finish(&self, clear: bool) -> Result<(), String> {
        self.seal();
        let (done, wait) = mpsc::channel();
        self.queue
            .send(DiskOp::Finish { clear, done })
            .map_err(|_| "cache writer stopped".to_owned())?;
        wait.recv()
            .map_err(|_| "cache clear did not finish".to_owned())?
    }

    #[cfg(test)]
    pub(crate) fn flush(&self) {
        let (done, wait) = mpsc::channel();
        if self.queue.send(DiskOp::Flush { done }).is_ok() {
            let _ = wait.recv();
        }
    }
}

fn apply(cache: &pc_cache::CacheStore, op: DiskOp, diag: &Diagnostics) {
    match op {
        DiskOp::Messages {
            channel,
            upserts,
            removes,
        } => {
            let upserts: Vec<(u64, &str)> = upserts
                .iter()
                .map(|(id, json)| (*id, json.as_str()))
                .collect();
            if cache.write_messages(channel, &upserts, &removes).is_err() {
                diag.record("cache", "write_failed");
            }
        }
        DiskOp::Ready {
            owner,
            mut account,
            navigation,
        } => {
            let account = ready_for_cache(&mut account);
            let user_id = account
                .get("user")
                .and_then(|user| user.get("id"))
                .and_then(serde_json::Value::as_str)
                .map(str::to_owned);
            let written = (|| -> Result<(), pc_cache::Error> {
                let account_json = serde_json::to_string(&account)
                    .map_err(|_| pc_cache::Error::SnapshotTooLarge)?;
                let navigation_json = serde_json::to_string(&navigation)
                    .map_err(|_| pc_cache::Error::SnapshotTooLarge)?;
                cache.write_ready(&owner, user_id.as_deref(), &account_json, &navigation_json)
            })();
            if written.is_err() {
                diag.record("cache", "write_failed");
            }
        }
        DiskOp::ClearContent { done } => {
            // Other accounts' files go on this thread too: `Finish` queues behind it, so
            // no next account can open its database while they are being deleted.
            let result = cache
                .clear_content()
                .and_then(|()| cache.remove_other_accounts());
            let _ = done.send(result.map_err(|error| error.to_string()));
        }
        DiskOp::Finish { clear, done } => {
            let result = if clear {
                cache.destroy().map_err(|error| error.to_string())
            } else {
                Ok(())
            };
            let _ = done.send(result);
        }
        #[cfg(test)]
        DiskOp::Flush { done } => {
            let _ = done.send(());
        }
    }
}

/// Top-level READY fields the offline start actually reads (`pc_account`'s
/// `apply_ready_ref` and its helpers). Anything else — present or future — is not
/// persisted, so a new sensitive field cannot ride into the cache by being unknown.
const READY_ROOT_KEYS: [&str; 15] = [
    "read_state",
    "user",
    "application",
    "users",
    "notes",
    "guilds",
    "merged_members",
    "private_channels",
    "presences",
    "merged_presences",
    "relationships",
    "user_guild_settings",
    "sessions",
    "user_settings",
    "user_settings_proto",
];

/// Guild fields the same projection reads (identity, settings, channels, members,
/// voice states, presences and the `properties` bundle they may arrive in).
const READY_GUILD_KEYS: [&str; 27] = [
    "id",
    "name",
    "icon",
    "roles",
    "owner_id",
    "unavailable",
    "channels",
    "threads",
    "members",
    "voice_states",
    "presences",
    "properties",
    "verification_level",
    "default_message_notifications",
    "explicit_content_filter",
    "afk_timeout",
    "system_channel_flags",
    "mfa_level",
    "premium_tier",
    "premium_subscription_count",
    "afk_channel_id",
    "system_channel_id",
    "preferred_locale",
    "banner",
    "splash",
    "description",
    "features",
];

/// Nested READY data has no catch-all object. Dynamic keys are only permitted
/// for the per-user notes map, whose values must be strings.
fn retain_offline_fields(value: &mut serde_json::Value, parent: &str) {
    match value {
        serde_json::Value::Object(map) => {
            map.retain(|key, child| {
                if parent == "notes" {
                    return key.parse::<u64>().is_ok() && child.is_string();
                }
                let keep = match parent {
                    "" => READY_ROOT_KEYS.contains(&key.as_str()),
                    "guilds" | "properties" => READY_GUILD_KEYS.contains(&key.as_str()),
                    _ => matches!(
                        key.as_str(),
                        "id" | "user"
                            | "user_id"
                            | "username"
                            | "global_name"
                            | "bot"
                            | "avatar"
                            | "avatar_decoration_data"
                            | "asset"
                            | "sku_id"
                            | "expires_at"
                            | "collectibles"
                            | "nameplate"
                            | "palette"
                            | "display_name_styles"
                            | "font_id"
                            | "effect_id"
                            | "colors"
                            | "clan"
                            | "primary_guild"
                            | "identity_enabled"
                            | "identity_guild_id"
                            | "tag"
                            | "badge"
                            | "banner"
                            | "premium_type"
                            | "name"
                            | "icon"
                            | "type"
                            | "flags"
                            | "guild_id"
                            | "owner_id"
                            | "channel_id"
                            | "parent_id"
                            | "position"
                            | "topic"
                            | "nsfw"
                            | "rate_limit_per_user"
                            | "permission_overwrites"
                            | "allow"
                            | "deny"
                            | "permissions"
                            | "hoist"
                            | "managed"
                            | "mentionable"
                            | "thread_metadata"
                            | "archived"
                            | "archive_timestamp"
                            | "locked"
                            | "invitable"
                            | "auto_archive_duration"
                            | "create_timestamp"
                            | "member"
                            | "member_count"
                            | "join_timestamp"
                            | "roles"
                            | "nick"
                            | "recipient_ids"
                            | "recipients"
                            | "is_message_request"
                            | "last_message_id"
                            | "nickname"
                            | "color"
                            | "entries"
                            | "read_state_type"
                            | "mention_count"
                            | "last_pin_timestamp"
                            | "last_viewed"
                            | "message_notifications"
                            | "channel_overrides"
                            | "muted"
                            | "mute_config"
                            | "end_time"
                            | "selected_time_window"
                            | "suppress_everyone"
                            | "suppress_roles"
                            | "mobile_push"
                            | "hide_muted_channels"
                            | "mute"
                            | "deaf"
                            | "self_mute"
                            | "self_deaf"
                            | "self_stream"
                            | "self_video"
                            | "suppress"
                            | "request_to_speak_timestamp"
                            | "guilds"
                            | "friends"
                            | "presence"
                            | "status"
                            | "activities"
                            | "application_id"
                            | "state"
                            | "details"
                            | "emoji"
                            | "animated"
                            | "timestamps"
                            | "start"
                            | "end"
                            | "assets"
                            | "large_image"
                            | "small_image"
                            | "large_text"
                            | "small_text"
                            | "party"
                            | "size"
                            | "buttons"
                            | "label"
                            | "sync_id"
                            | "guild_folders"
                            | "guild_ids"
                            | "guild_positions"
                            | "theme"
                            | "locale"
                            | "custom_status"
                            | "text"
                            | "emoji_id"
                            | "emoji_name"
                            | "settings"
                            | "proto"
                    ),
                };
                if keep {
                    retain_offline_fields(child, key);
                }
                keep
            });
        }
        serde_json::Value::Array(items) => {
            for item in items {
                retain_offline_fields(item, parent);
            }
        }
        _ => {}
    }
}

fn ready_for_cache(value: &mut serde_json::Value) -> serde_json::Value {
    // The account projection uses only the aggregate presence. Never persist
    // individual session IDs or the rest of the device list.
    if let Some(sessions) = value.get_mut("sessions").and_then(|v| v.as_array_mut())
        && !sessions.is_empty()
    {
        let index = sessions
            .iter()
            .position(|v| v["session_id"] == "all")
            .unwrap_or(0);
        sessions.swap(0, index);
        sessions.truncate(1);
    }
    retain_offline_fields(value, "");
    value.take()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicU64;

    static NEXT: AtomicU64 = AtomicU64::new(1);

    fn temp_cache() -> (Arc<pc_cache::CacheStore>, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "panecord-disk-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let cache = Arc::new(pc_cache::CacheStore::open(dir.to_str().unwrap()).unwrap());
        (cache, dir)
    }

    fn navigation() -> Box<pc_store::NavigationSnapshot> {
        Box::new(pc_store::NavigationSnapshot {
            user_id: Some(7),
            ..Default::default()
        })
    }

    fn ready(owner: &str, marker: &str) -> DiskOp {
        DiskOp::Ready {
            owner: owner.to_owned(),
            account: serde_json::json!({"user": {"id": "7"}, "marker": marker}),
            navigation: navigation(),
        }
    }

    #[test]
    fn ready_writes_stamp_the_owner_and_only_allowlisted_fields() {
        let (cache, dir) = temp_cache();
        cache.replace_owner("owner-a", None).unwrap();
        let writer = DiskWriter::start(
            cache.clone(),
            Arc::new(AtomicBool::new(true)),
            Diagnostics::new(),
        );
        writer.submit(DiskOp::Ready {
            owner: "owner-a".into(),
            account: serde_json::json!({
                "user": {"id": "7", "username": "someone", "refresh_token": "leak", "new_private_field":"leak"},
                "guilds": [{
                    "id": "9", "name": "Fixture",
                    "device_fingerprint": "leak",
                    "emojis": [{"id": "1"}],
                    "channels": [{"id": "3", "name": "general", "access_token": "leak", "unknown_inside_channel":"leak"}],
                }],
                "sessions":[{"session_id":"leak","status":"idle"},{"session_id":"all","status":"online"}],
                "brand_new_sensitive_field": "leak",
                "analytics_token": "leak",
            }),
            navigation: navigation(),
        });
        writer.flush();
        let stored = cache.get_snapshot("account").expect("snapshot written");
        assert!(stored.contains("online"));
        assert!(!stored.contains("session_id"));
        assert!(stored.contains("someone"), "{stored}");
        assert!(stored.contains("general"), "{stored}");
        for leaked in [
            "refresh_token",
            "device_fingerprint",
            "emojis",
            "brand_new_sensitive_field",
            "analytics_token",
            "access_token",
            "\"leak\"",
        ] {
            assert!(!stored.contains(leaked), "{leaked} survived in {stored}");
        }
        assert_eq!(cache.account_hash().as_deref(), Some("owner-a"));
        assert_eq!(cache.account_user_id().as_deref(), Some("7"));
        assert!(cache.get_snapshot("navigation").is_some());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn paused_logout_cannot_erase_the_new_owners_history() {
        let (old, dir) = temp_cache();
        old.bind_session("a").unwrap();
        let writer = DiskWriter::start(old, Arc::new(AtomicBool::new(true)), Diagnostics::new());
        let sealed = Arc::new(std::sync::Barrier::new(2));
        let release = Arc::new(std::sync::Barrier::new(2));
        let logout = std::thread::spawn({
            let sealed = sealed.clone();
            let release = release.clone();
            move || {
                writer.seal();
                sealed.wait();
                release.wait();
                writer.finish(true)
            }
        });
        sealed.wait();
        let open = || pc_cache::CacheStore::open(dir.to_str().unwrap()).unwrap();
        let next = open();
        next.bind_session("b").unwrap();
        next.upsert_message(10, 11, "new owner").unwrap();
        release.wait();
        assert!(logout.join().unwrap().is_err());
        let reopened = open();
        assert_eq!(reopened.account_hash().as_deref(), Some("b"));
        assert_eq!(reopened.messages(10, 10), vec![(11, "new owner".into())]);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn clearing_removes_other_accounts_before_the_writer_answers() {
        let (_, dir) = temp_cache();
        let open = |id: u64| {
            pc_cache::CacheStore::open_account(dir.to_str().unwrap(), &id.to_string(), Some(id))
                .unwrap()
        };
        let other = open(2);
        let writer = DiskWriter::start(
            Arc::new(open(1)),
            Arc::new(AtomicBool::new(true)),
            Diagnostics::new(),
        );
        writer.clear_content().unwrap();
        assert!(!other.path().exists());
    }

    #[test]
    fn manual_clear_drains_old_writes_and_allows_new_ones() {
        let (cache, dir) = temp_cache();
        cache.bind_session("a").unwrap();
        let writer = DiskWriter::start(
            cache.clone(),
            Arc::new(AtomicBool::new(true)),
            Diagnostics::new(),
        );
        let write = |id| {
            writer.submit(DiskOp::Messages {
                channel: 1,
                upserts: vec![(id, "{}".into())],
                removes: vec![],
            })
        };
        writer.submit(ready("a", "first"));
        write(1);
        writer.clear_content().unwrap();
        assert!(cache.ready_pair().is_none());
        assert!(cache.messages(1, 10).is_empty());
        write(2);
        writer.finish(false).unwrap();
        assert_eq!(cache.messages(1, 10), vec![(2, "{}".into())]);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn ordinary_shutdown_drains_work_admitted_before_seal() {
        let (cache, dir) = temp_cache();
        cache.bind_session("a").unwrap();
        let enabled = Arc::new(AtomicBool::new(true));
        let writer = DiskWriter::start(cache.clone(), enabled.clone(), Diagnostics::new());
        writer.submit(ready("a", "first"));
        writer.seal();
        enabled.store(false, Ordering::SeqCst);
        writer.finish(false).unwrap();
        assert!(cache.ready_pair().is_some());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_sealed_writer_cannot_write_after_the_clear() {
        let (cache, dir) = temp_cache();
        cache.replace_owner("owner-a", None).unwrap();
        let writer = DiskWriter::start(
            cache.clone(),
            Arc::new(AtomicBool::new(true)),
            Diagnostics::new(),
        );
        writer.submit(ready("owner-a", "first"));
        writer.flush();
        assert!(cache.get_snapshot("account").is_some());
        writer.seal();
        writer.submit(ready("owner-a", "after-seal"));
        writer.finish(true).unwrap();
        // Even a write submitted after the clear is refused by the seal.
        writer.submit(ready("owner-a", "after-clear"));
        assert!(writer.finish(true).is_err());
        writer.flush();
        drop(writer);
        let reopened = pc_cache::CacheStore::open(dir.to_str().unwrap()).unwrap();
        assert_eq!(reopened.get_snapshot("account"), None);
        assert_eq!(reopened.get_snapshot("navigation"), None);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_disabled_cache_refuses_writes_but_still_clears() {
        let (cache, dir) = temp_cache();
        cache.put_snapshot("account", "{}").unwrap();
        let writer = DiskWriter::start(
            cache.clone(),
            Arc::new(AtomicBool::new(false)),
            Diagnostics::new(),
        );
        writer.submit(ready("owner-a", "refused"));
        writer.submit(DiskOp::Messages {
            channel: 1,
            upserts: vec![(1, "{}".into())],
            removes: vec![],
        });
        writer.flush();
        assert_eq!(cache.get_snapshot("account").as_deref(), Some("{}"));
        assert_eq!(cache.messages(1, 10).len(), 0);
        writer.finish(true).unwrap();
        assert_eq!(cache.get_snapshot("account"), None);
        let _ = std::fs::remove_dir_all(dir);
    }
}
