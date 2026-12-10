//! Ordered, best-effort writes to the SQLite cache on one dedicated thread, so the
//! gateway loop and history requests never wait on disk I/O or READY serialization.
use std::sync::{Arc, mpsc};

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
    Ready {
        account: serde_json::Value,
        navigation: Box<pc_store::NavigationSnapshot>,
    },
    /// Clears the cache after everything queued before it; `done` fires afterwards.
    Clear { done: mpsc::Sender<()> },
    #[cfg(test)]
    Flush { done: mpsc::Sender<()> },
}

#[derive(Clone)]
pub(crate) struct DiskWriter {
    queue: mpsc::SyncSender<DiskOp>,
}

impl DiskWriter {
    pub(crate) fn start(cache: Arc<pc_cache::CacheStore>) -> Self {
        let (queue, ops) = mpsc::sync_channel(QUEUE);
        let spawned = std::thread::Builder::new()
            .name("panecord-cache".into())
            .spawn(move || {
                // Ends when the last sender (the owning client) is dropped.
                while let Ok(op) = ops.recv() {
                    apply(&cache, op);
                }
            });
        if spawned.is_err() {
            // Without a writer thread every send fails and writes are skipped.
            let (queue, _) = mpsc::sync_channel(0);
            return Self { queue };
        }
        Self { queue }
    }

    /// Never blocks: a full queue drops the write.
    pub(crate) fn submit(&self, op: DiskOp) {
        let _ = self.queue.try_send(op);
    }

    /// Clears after every earlier write and waits for it. Blocking; call off async workers.
    pub(crate) fn clear_blocking(&self) {
        let (done, wait) = mpsc::channel();
        if self.queue.send(DiskOp::Clear { done }).is_ok() {
            let _ = wait.recv();
        }
    }

    #[cfg(test)]
    pub(crate) fn flush(&self) {
        let (done, wait) = mpsc::channel();
        if self.queue.send(DiskOp::Flush { done }).is_ok() {
            let _ = wait.recv();
        }
    }
}

fn apply(cache: &pc_cache::CacheStore, op: DiskOp) {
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
            let _ = cache.write_messages(channel, &upserts, &removes);
        }
        DiskOp::Ready {
            mut account,
            navigation,
        } => {
            prune_ready_for_cache(&mut account);
            if let Ok(json) = serde_json::to_string(&account) {
                let _ = cache.put_snapshot("account", &json);
            }
            if let Ok(json) = serde_json::to_string(&navigation) {
                let _ = cache.put_snapshot("navigation", &json);
            }
        }
        DiskOp::Clear { done } => {
            let _ = cache.clear();
            let _ = done.send(());
        }
        #[cfg(test)]
        DiskOp::Flush { done } => {
            let _ = done.send(());
        }
    }
}

/// Drops heavy READY fields that `pc_account::AccountState::apply_ready_ref` never reads
/// (guild emojis, stickers, soundboard sounds, experiments, trace metadata) before
/// persisting the startup cache, shrinking disk size and cold-launch JSON parse cost.
fn prune_ready_for_cache(value: &mut serde_json::Value) {
    let Some(root) = value.as_object_mut() else {
        return;
    };
    for key in [
        "_trace",
        "apex_experiments",
        "guild_experiments",
        "analytics_token",
        "consents",
        "geo_ordered_rtc_regions",
        "static_client_session_id",
        "tutorial",
    ] {
        root.remove(key);
    }
    if let Some(guilds) = root
        .get_mut("guilds")
        .and_then(serde_json::Value::as_array_mut)
    {
        for guild in guilds {
            let Some(obj) = guild.as_object_mut() else {
                continue;
            };
            for key in [
                "emojis",
                "stickers",
                "soundboard_sounds",
                "experiments",
                "premium_features",
                "incidents_data",
                "guild_space_settings",
                "guild_scheduled_events",
                "stage_instances",
                "embedded_activities",
                "activity_instances",
                "application_command_counts",
            ] {
                obj.remove(key);
            }
        }
    }
}
