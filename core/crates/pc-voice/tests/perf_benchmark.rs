use pc_voice::video_sps::normalize_nal;
use std::time::Instant;

#[test]
fn bench_sps_normalize() {
    if std::env::var("PANECORD_PERF_BASELINE").as_deref() != Ok("1") {
        return;
    }
    // Minimal Baseline Profile H.264 SPS (profile=66, level=31, refs=2, no VUI)
    let sps: &[u8] = &[0x67, 0x42, 0x00, 0x1f, 0x95, 0xa8, 0x14, 0x01, 0x6e, 0x40];
    let normalized = normalize_nal(sps).unwrap();
    assert!(normalized.len() > sps.len());

    let start = Instant::now();
    let mut sum = 0usize;
    for _ in 0..50_000 {
        sum += normalize_nal(sps).unwrap().len();
    }
    let elapsed = start.elapsed();
    assert!(sum > 0);
    println!(
        "RUST_BENCH pc_voice sps_normalize_50k_ms={:.3}",
        elapsed.as_secs_f64() * 1000.0
    );
}
