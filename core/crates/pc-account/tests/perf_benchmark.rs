use pc_account::AccountState;
use serde_json::json;
use std::time::Instant;

#[test]
fn bench_guild_channel_permissions_large_guild() {
    if std::env::var("PANECORD_PERF_BASELINE").as_deref() != Ok("1") {
        return;
    }
    let roles: Vec<_> = std::iter::once(json!({"id": "g1", "permissions": "0"}))
        .chain((1..=200).map(|i| json!({"id": format!("r{i}"), "permissions": "1024"})))
        .collect();
    let member_roles: Vec<_> = (150..=200).map(|i| json!(format!("r{i}"))).collect();
    let channels: Vec<_> = (1..=500)
        .map(|i| {
            json!({
                "id": format!("c{i}"),
                "type": 0,
                "permission_overwrites": [
                    {"id": "g1", "type": 0, "deny": "0", "allow": "0"},
                    {"id": "r180", "type": 0, "deny": "0", "allow": "8192"}
                ]
            })
        })
        .collect();
    let state = AccountState::default();
    state
        .apply_ready(json!({
            "user": {"id": "u1"},
            "guilds": [{
                "id": "g1",
                "owner_id": "owner",
                "roles": roles,
                "members": [{"user": {"id": "u1"}, "roles": member_roles}],
                "channels": channels
            }]
        }))
        .unwrap();

    let start = Instant::now();
    let mut total = 0usize;
    for _ in 0..100 {
        total += state.guild_channel_visibilities("g1").unwrap().len();
        total += state.guild_manageable_channels("g1").unwrap().len();
    }
    let elapsed = start.elapsed();
    assert_eq!(total, 100 * 1000);
    println!(
        "RUST_BENCH pc_account permissions_500ch_200roles_x100_ms={:.3}",
        elapsed.as_secs_f64() * 1000.0
    );
}
