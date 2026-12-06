use std::time::Instant;

#[test]
fn bench_markdown_pathological_and_typical() {
    if std::env::var("PANECORD_PERF_BASELINE").as_deref() != Ok("1") {
        return;
    }
    // 1. Unclosed fences across 2000 lines (still well within MAX_INPUT_BYTES = 32 KiB)
    let fences = "```rust\n".repeat(2_000);
    let t0 = Instant::now();
    let d_fence = pc_markdown::parse(&fences);
    let fence_ms = t0.elapsed().as_secs_f64() * 1000.0;
    assert!(!d_fence.blocks.is_empty());

    // 2. Bare URL followed by 10,000 unbalanced closing parens
    let parens = format!("https://example.com/{}", ")".repeat(10_000));
    let t1 = Instant::now();
    let d_url = pc_markdown::parse(&parens);
    let url_ms = t1.elapsed().as_secs_f64() * 1000.0;
    assert!(!d_url.blocks.is_empty());

    // 3. Typical messages
    let samples = [
        "Hey **everyone**, check out https://discord.com/channels/1/2/3 and ||spoiler||!",
        "> quoted line\n> second line\n\nNormal paragraph with `inline_code` and ~~strike~~.",
        "```rust\nfn main() { println!(\"hello\"); }\n```\nAfter code <@123456789>",
        "Just a normal plain chat message with no special formatting at all.",
    ];
    let t2 = Instant::now();
    let mut total_blocks = 0usize;
    for _ in 0..2_500 {
        for s in &samples {
            total_blocks += pc_markdown::parse(s).blocks.len();
        }
    }
    let typical_ms = t2.elapsed().as_secs_f64() * 1000.0;
    assert!(total_blocks > 0);

    println!(
        "RUST_BENCH pc_markdown fences2000_ms={fence_ms:.3} url_parens10k_ms={url_ms:.3} typical10k_ms={typical_ms:.3}"
    );
}
