use pc_cache::{CacheStore, MAX_CHANNELS, MAX_MESSAGE_BYTES, MAX_MESSAGES_PER_CHANNEL};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT: AtomicU64 = AtomicU64::new(10_000);

fn temp_dir() -> std::path::PathBuf {
    let path = std::env::temp_dir().join(format!(
        "panecord-cache-prop-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&path);
    path
}

#[test]
fn prop_cache_store_bounds_ordering_and_same_second_lru() {
    let dir = temp_dir();
    let cache = CacheStore::open(dir.to_str().unwrap()).unwrap();

    // Limit 0 returns 0 messages, not 1.
    cache.upsert_message(1, 10, r#"{"id":"10"}"#).unwrap();
    assert!(cache.messages(1, 0).is_empty());

    // Oversized messages are silently skipped without corrupting valid rows.
    let huge = "x".repeat(MAX_MESSAGE_BYTES + 1);
    cache.upsert_message(1, 11, &huge).unwrap();
    assert_eq!(cache.messages(1, 10).len(), 1);

    // Writing to MAX_CHANNELS + 10 channels in the same second MUST retain the most recently
    // written channel and evict the oldest channel (counterexample previously failed under
    // 1-second timestamp ties).
    for ch in 10..(10 + MAX_CHANNELS as u64 + 10) {
        cache
            .upsert_message(ch, 100 + ch, &format!(r#"{{"id":"{}"}}"#, 100 + ch))
            .unwrap();
        let rows = cache.messages(ch, 10);
        assert_eq!(
            rows.len(),
            1,
            "most recently written channel {ch} must not be immediately evicted"
        );
    }
    // Channel 1 (written first) must have been evicted, while the newest MAX_CHANNELS remain.
    assert!(cache.messages(1, 10).is_empty());
    for ch in (10 + 10)..(10 + MAX_CHANNELS as u64 + 10) {
        assert_eq!(cache.messages(ch, 10).len(), 1);
    }

    // Returned messages are always strictly ascending and bounded by MAX_MESSAGES_PER_CHANNEL.
    let page: Vec<(u64, String)> = (1..=(MAX_MESSAGES_PER_CHANNEL as u64 + 25))
        .rev()
        .map(|id| (id, format!(r#"{{"id":"{id}"}}"#)))
        .collect();
    cache.upsert_messages(999, &page).unwrap();
    let rows = cache.messages(999, MAX_MESSAGES_PER_CHANNEL + 50);
    assert_eq!(rows.len(), MAX_MESSAGES_PER_CHANNEL);
    assert!(rows.windows(2).all(|w| w[0].0 < w[1].0));
    assert_eq!(rows.first().unwrap().0, 26);
    assert_eq!(rows.last().unwrap().0, MAX_MESSAGES_PER_CHANNEL as u64 + 25);

    let _ = std::fs::remove_dir_all(dir);
}
