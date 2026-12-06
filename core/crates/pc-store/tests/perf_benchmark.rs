use pc_model::GatewayEvent;
use pc_store::MessageCache;
use serde_json::json;
use std::time::Instant;

fn make_msg(id: u64, channel: u64) -> serde_json::Value {
    json!({
        "id": id.to_string(),
        "channel_id": channel.to_string(),
        "author": {"id": "5", "username": "alice"},
        "content": "hello world",
        "timestamp": "2026-11-09T10:00:00Z"
    })
}

#[test]
fn bench_message_cache_mutations_with_tombstones() {
    if std::env::var("PANECORD_PERF_BASELINE").as_deref() != Ok("1") {
        return;
    }
    let mut cache = MessageCache::default();
    for id in 1..=1_500u64 {
        let msg: pc_model::Message = serde_json::from_value(make_msg(id, 1)).unwrap();
        cache.insert(msg);
    }
    for id in 10_000..11_024u64 {
        let ev = GatewayEvent::from_dispatch(
            "MESSAGE_DELETE",
            json!({"id": id.to_string(), "channel_id": "1"}),
        )
        .unwrap();
        cache.apply(ev, None);
    }
    let page: Vec<pc_model::Message> = (10_000..10_200u64)
        .map(|id| serde_json::from_value(make_msg(id, 1)).unwrap())
        .collect();

    let start = Instant::now();
    for i in 0..500u64 {
        let ev = GatewayEvent::from_dispatch(
            "MESSAGE_DELETE",
            json!({"id": (20_000 + i).to_string(), "channel_id": "1"}),
        )
        .unwrap();
        let _ = cache.apply(ev, None);
    }
    let deletes_elapsed = start.elapsed();

    let snap_start = Instant::now();
    for _ in 0..50 {
        let ticket = cache.begin_snapshot(1);
        let _ = cache.merge_snapshot(ticket, page.clone(), true);
    }
    let snap_elapsed = snap_start.elapsed();

    println!(
        "RUST_BENCH pc_store deletes500_ms={:.3} snapshots50_ms={:.3}",
        deletes_elapsed.as_secs_f64() * 1000.0,
        snap_elapsed.as_secs_f64() * 1000.0
    );
}
