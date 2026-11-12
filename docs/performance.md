# B6 preparation: synthetic baseline

This change adds measurement only. No diff, timeline eviction/window cap, height-key change, LRU, image-budget change or media optimization is implemented.

## Reproduce without launching the app

From the repository root:

```sh
./scripts/performance-baseline.sh
```

The script prints the toolchain/OS, then runs `PANECORD_PERF_BASELINE=1 /usr/bin/time -l ./scripts/swiftw test --package-path app --filter PerformanceBaselineTests`. Ordinary CI runs the fixture correctness test but skips the expensive baseline body unless that explicit environment variable is set. There are no timing or RSS thresholds. Counts and final contents are correctness assertions.

The DEBUG fixture consists of exactly 10,000 ascending synthetic messages with fixed dates, a synthetic author, plain text, no attachments, avatar URLs, credentials, transport or session. Three reproducible batches change 100 distinct messages each. Batches 0–99 cover disjoint sets; subsequent cycles increase reaction counts. The baseline uses an isolated service double and a UTC calendar; it does not instantiate AppSession or use the app's startup path, Keychain, network, media cache or user data.

The test loads a real ChannelTimeline with page size 10,000, calls `receive` for each of 300 changes, and delivers one MessageListController update initially and after each batch (four total). It instantiates AppKit/SwiftUI rows in the test process with no window and no application launch. Geometry is deliberately unwindowed: the existing height delegate falls back to 700-point width. It then requests rows 1–100 twice and verifies the second pass does not calculate heights again. Table layout may request additional heights; their exact count is reported, not asserted across OS releases. This is a reproducible algorithm/row-sizing workload, not a scrolling benchmark. Mutation phase includes synthetic batch generation; table phase includes synchronous layout/sizing inside update. Total elapsed excludes compilation, but includes fixture load and controller construction.

`getrusage(RUSAGE_SELF).ru_maxrss` reports the **test process lifetime peak RSS in bytes on macOS**, sampled after the workload; it is not current RSS, a delta, or app RSS. `/usr/bin/time -l` wraps SwiftPM and may report a compiler/child high-water mark; its maximum RSS must not be attributed to PaneCord or to the test workload. No CPU idle, startup, live-session memory, 120 Hz frame pacing, Instruments trace or rendered-window measurement was performed.

## Captured results (2026-11-12)

Base: `main` at `5abbc3ca32640825267c22040a301a89f378406b`, with the B6 preparation working-tree changes. Apple Silicon arm64, macOS 27.0.1 (26A434), Apple Swift 6.4 (`swiftlang-6.4.0.34.1`, clang `2100.3.34.1`), swift-driver 1.168.6. CLT `/Library/Developer/CommandLineTools`, macOS 26.5 SDK selected by `scripts/swiftw`; Debug (`-Onone`), Swift Testing 2084. Host contention, locale/font environment and toolchain affect elapsed time and row sizing.

First captured run, exact command above:

```text
B6_TEST_PROCESS peakRSSBytes=192102400
B6_BASELINE messages=10000 batches=3 changes=300 elapsed=54.0364765 seconds consume=0 timelineCommit=301 tableUpdate=4 tableReload=4 visibleReload=0 heightCalculation=500
```

Both baseline tests passed. SwiftPM build took 35.40 seconds; outer time was 91.29 seconds, with 1,170,341,888 bytes maximum RSS (build/tool process scope, not application RSS). Final run with phase timing and explicit UTC calendar, same command:

```text
B6_PHASES reactionMutation=17.211796333 seconds tableUpdates=0.743227584 seconds
B6_TEST_PROCESS peakRSSBytes=187973632
B6_BASELINE messages=10000 batches=3 changes=300 elapsed=47.6723275 seconds consume=0 timelineCommit=301 tableUpdate=4 tableReload=4 visibleReload=0 heightCalculation=500
```

Both tests passed again. Build: 31.90 seconds; outer time: 95.78 seconds; outer maximum RSS: 1,171,013,632 bytes (build/tool process scope). The outer time also includes SwiftPM overhead/waiting. These are two pre-optimization observations, not a before/after improvement claim. A package build/test was also queued on this host; neither run is an idle-host microbenchmark. Timing variation is expected. The 17.21-second reaction phase supports investigating repeated commits before table diffing; the remainder includes initial timeline loading, construction and explicit sizing and must not be attributed to table updates.

## Signposts and privacy

`PerformanceTrace` uses `os_signpost` in the points-of-interest category, subsystem `app.panecord.PaneCord`. Intervals cover AppSession.consume (including rejected batches), ChannelTimeline.commit, table update, full/visible reload and actual `sizeThatFits` cache misses. Each interval has a static name and generated signpost ID; it never accepts message text, user/channel/message IDs, tokens or payload metadata. Disabled signposts return an invalid ID. DEBUG counters are MainActor isolated and nil by default; tests explicitly enable/reset them. No file logger or telemetry is added. Consume is instrumented but deliberately **not exercised or measured** by this baseline (`consume=0`): the harness bypasses the real session and bridge.

## Optional isolated mock preset

`-PaneCordMock YES -PaneCordMockStress YES` (DEBUG builds only) selects a dedicated synthetic DM, loads all 10,000 messages and applies three batches of 100 reactions, yielding between batches. Both explicit mock mode and the stress flag are required; the stress flag alone cannot select a service or enable a real-session path. AppModel additionally requires an actual MockDiscordClient before using the preset. Release builds reject the guard and omit fixture generation. This preset was not launched in this batch; automated evidence comes from the test process. The synthetic channel is separate from ordinary generated mock history. There is no timer or autonomous ongoing traffic.

## Next bounded B6a experiment and B6b concerns

The baseline exposes 300 full timeline builds/sorts for 300 reaction changes, even with only three observed table deliveries. Start with a bounded batch-upsert API that preserves current nonce/deletion/ordering semantics but commits once per incoming messages operation batch; retain single-message behavior and add equivalence tests for duplicates, remove/upsert order and grouping neighbors. Re-run this harness using the same 300 mutations and compare commit counts and elapsed phases. This is a recommendation only, not implemented here. Follow with the planned ID/revision table diff and height-key work, with anchor/grouping correctness tests; the present four full reloads and height counts establish the pre-change behavior.

Timelines remain uncapped in Swift and retained in AppModel; no long-session memory bound is established. The existing image NSCache budget remains **192 MiB**, which does not bound all live images/animation frames or process RSS. MediaPipeline performs synchronous disk reads/writes (including migration and purge) under its lifecycle NSLock. Even off MainActor, lock contention can block lifecycle/consumer work; profile lock hold/wait and I/O latency in B6b before changing serialization. This harness contains no media and cannot quantify that concern. Real-app frame pacing, idle CPU, startup and long-session allocations remain separate future measurements on an isolated mock bundle.

## Validation of this batch

Passed `./scripts/swiftw build --package-path app/PaneCordCore`, `./scripts/swiftw test --package-path app/PaneCordCore` (5 reported tests, including 2 skipped opt-in network checks), `./scripts/swiftw build --package-path app`, and `./scripts/swiftw test --package-path app` (108 tests, including the added lightweight 100-reaction event-count/unchanged-ID/text regression; expensive baseline body is opt-in). The two explicit baseline runs above passed. `bash -n scripts/performance-baseline.sh` and `git diff --check` passed. Existing CLT linker search-path and Text concatenation deprecation warnings remain. Rust/FFI was unchanged and was not rebuilt. No browser, app/window launch, account, Keychain, network or user-cache inspection, commit or push was performed.
