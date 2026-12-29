# B6 synthetic baseline and bounded B6a batching

B6a adds ordered channel-message batch mutation with one final timeline commit. The next bounded step adds incremental table operations and identity/version/layout/width height entries; timeline retention and media budgets are separate work.

## Reproduce without launching the app

From the repository root:

```sh
./scripts/performance-baseline.sh
```

The script prints the toolchain/OS, then runs `PANECORD_PERF_BASELINE=1 /usr/bin/time -l ./scripts/swiftw test --package-path app --filter PerformanceBaselineTests`. Ordinary CI runs the fixture correctness test but skips the expensive baseline body unless that explicit environment variable is set. There are no timing or RSS thresholds. Counts and final contents are correctness assertions.

The DEBUG fixture consists of exactly 10,000 ascending synthetic messages with fixed dates, a synthetic author, plain text, no attachments, avatar URLs, credentials, transport or session. Three reproducible batches change 100 distinct messages each. Batches 0–99 cover disjoint sets; subsequent cycles increase reaction counts. The baseline uses an isolated service double and a UTC calendar; it does not instantiate AppSession or use the app's startup path, Keychain, network, media cache or user data.

The test loads a real ChannelTimeline with page size 10,000, calls `apply` once for each ordered 100-upsert batch (300 changes total), and delivers one MessageListController update initially and after each batch (four total). It instantiates AppKit/SwiftUI rows in the test process with no window and no application launch. Geometry is deliberately unwindowed: the existing height delegate falls back to 700-point width. It then requests rows 1–100 twice and verifies the second pass does not calculate heights again. Table layout may request additional heights; their exact count is reported, not asserted across OS releases. This is a reproducible algorithm/row-sizing workload, not a scrolling benchmark. Mutation phase includes synthetic batch generation; table phase includes synchronous layout/sizing inside update. Total elapsed excludes compilation, but includes fixture load and controller construction.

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

## B6a captured result (2026-11-12)

Working tree based on `main` at `1c237b7`, same Debug toolchain/host and exact 10,000-message, three-by-100-reaction fixture above, using the real ordered batch API. Command: `./scripts/performance-baseline.sh`.

```text
B6_PHASES reactionMutation=0.311455625 seconds tableUpdates=0.793709666 seconds
B6_TEST_PROCESS peakRSSBytes=178913280
B6_BASELINE messages=10000 batches=3 changes=300 elapsed=31.449901375 seconds consume=0 timelineCommit=4 tableUpdate=4 tableReload=4 visibleReload=0 heightCalculation=500
```

The pre-change phase-timed observation remains above: 301 commits, reaction mutation 17.211796333 s, table updates 0.743227584 s, total 47.6723275 s. B6a performs four commits (initial load plus three batches); table reload and height calculation counts remain four and 500. Reaction mutation measured 0.3115 s in this observation. This is an algorithmic test-process comparison, with ordinary host/build contention, not a controlled statistical speedup or a 120 Hz/frame-pacing claim. Initial fixture/controller/row sizing work still dominates the remaining total. All three baseline tests passed. Build took 32.58 s; outer wall time 66.01 s and maximum RSS 1,168,850,944 bytes describe SwiftPM/build/test scope, not app memory. No memory-budget improvement is claimed.

## Signposts and privacy

`PerformanceTrace` uses `os_signpost` in the points-of-interest category, subsystem `app.panecord.PaneCord`. Intervals cover AppSession.consume (including rejected batches), ChannelTimeline.commit, table update, full/visible reload and actual `sizeThatFits` cache misses. Each interval has a static name and generated signpost ID; it never accepts message text, user/channel/message IDs, tokens or payload metadata. Disabled signposts return an invalid ID. DEBUG counters are MainActor isolated and nil by default; tests explicitly enable/reset them. No file logger or telemetry is added. Consume is instrumented but deliberately **not exercised or measured** by this baseline (`consume=0`): the harness bypasses the real session and bridge.

## Optional isolated mock preset

`-PaneCordMock YES -PaneCordMockStress YES` (DEBUG builds only) selects a dedicated synthetic DM, loads all 10,000 messages and applies three batches of 100 reactions, yielding between batches. Both explicit mock mode and the stress flag are required; the stress flag alone cannot select a service or enable a real-session path. AppModel additionally requires an actual MockDiscordClient before using the preset. Release builds reject the guard and omit fixture generation. This preset was not launched in this batch; automated evidence comes from the test process. The synthetic channel is separate from ordinary generated mock history. There is no timer or autonomous ongoing traffic.

## B6a implementation and B6b concerns

`ChannelTimeline.apply` reduces ordered upsert/remove operations using batch-local ID/nonce indexes and stable slots, then sorts and builds grouping once if any operation would have committed. Single `receive`/`remove` calls use the same reducer. Index construction and final materialization still take O(n) space/work per batch; ordinary unique-ID upserts use indexed lookup per operation. Stable per-ID ranks preserve the legacy first-match order even for conflicting sent nonces, without an intermediate sort. This is not a retained-index or memory-bound redesign. Missing deletes and tombstone-rejected upserts still do not publish; snapshot tombstones and optimistic nonce confirmations update during reduction. The final change hint matches the last effective sequential operation. `AppSession.consume` maps each selected-channel `.messages` operation array to this API in order; reset/epoch handling and ignored bridge operations retain their existing behavior. The explicit mock stress preset and baseline also use this API.

Regression coverage compares mixed batches with sequential calls and a copy of the original reduction rules, including duplicate IDs/nonces, pending replacements, remove/upsert order and grouping. Controlled snapshot/send tests cover tombstone rejection and late send success/failure after nonce echo/edit/delete; a real `AppSession.consume` test checks one revision for a mixed message batch and rejection of a stale epoch. The harness continues to bypass AppSession (`consume=0`); its timings measure timeline mutation and row work only. Follow with the planned ID/revision table diff and height-key work, with anchor/grouping correctness tests.

Timelines remain uncapped in Swift and retained in AppModel; no long-session memory bound is established. The existing image NSCache budget remains **192 MiB**, which does not bound all live images/animation frames or process RSS. MediaPipeline performs synchronous disk reads/writes (including migration and purge) under its lifecycle NSLock. Even off MainActor, lock contention can block lifecycle/consumer work; profile lock hold/wait and I/O latency in B6b before changing serialization. This harness contains no media and cannot quantify that concern. Real-app frame pacing, idle CPU, startup and long-session allocations remain separate future measurements on an isolated mock bundle.

## Validation of the pre-optimization preparation

Passed `./scripts/swiftw build --package-path app/PaneCordCore`, `./scripts/swiftw test --package-path app/PaneCordCore` (5 reported tests, including 2 skipped opt-in network checks), `./scripts/swiftw build --package-path app`, and `./scripts/swiftw test --package-path app` (108 tests, including the added lightweight 100-reaction event-count/unchanged-ID/text regression; expensive baseline body is opt-in). The two explicit baseline runs above passed. `bash -n scripts/performance-baseline.sh` and `git diff --check` passed. Existing CLT linker search-path and Text concatenation deprecation warnings remain. Rust/FFI was unchanged and was not rebuilt. No browser, app/window launch, account, Keychain, network or user-cache inspection, commit or push was performed.


## B6a validation

Passed full Swift builds and tests for `app/PaneCordCore` (5 tests reported, including 2 skipped opt-in network checks) and `app` (110 tests), plus the explicit baseline (3 tests). The full app suite includes the original-reducer oracle, ordered batch/sequential equivalence, nonce echo followed by edit with late send success/failure, deletion during overlapping history/send snapshots with and without an echo, and actual ChangeBatch consume commit counts. `bash -n scripts/performance-baseline.sh` and `git diff --check` passed. Existing CLT linker search-path warnings remain. Rust/FFI was unchanged and was not rebuilt. No app/browser/window launch, account/network/Keychain/cache inspection, screenshot, commit, push or subdelegation was performed.

## B6a incremental table and bounded height versions (2026-11-12)

Working tree based on `main` at `8d637f5`, before the independently implemented timeline/media budgets. The baseline explicitly sets `messageLimit: 10_000` to preserve this workload when the production cap is integrated. The exact `./scripts/performance-baseline.sh` command, same 10,000-message / three-by-100-reaction fixture and Debug toolchain, produced:

```text
B6_PHASES reactionMutation=0.310370084 seconds tableUpdates=1.479706708 seconds
B6_TEST_PROCESS peakRSSBytes=201064448
B6_BASELINE messages=10000 batches=3 changes=300 elapsed=32.007110417 seconds rowInsertion=0 rowRemoval=0 rowReload=3 tableDiff=3 consume=0 timelineCommit=4 tableUpdate=4 tableReload=1 visibleReload=0 heightCalculation=500
```

Compared with the previous ordered-batch observation above: commits remain 4; full reload calls decrease from 4 to 1, replaced by 3 targeted row-reload calls. Height calculations remain 500. The new counters count API transactions, not individual rows. Table phase was 1.4797 s versus 0.7937 s previously, total 32.0071 s versus 31.4499 s; these separate, contended Debug observations do not establish a timing or RSS improvement. In particular, this fixture does not demonstrate fewer sizing misses: its changed rows still require sizing. Repeated explicit sizing hits the cache, and a separate 1,000-edit regression verifies retained entries stay bounded by live row count. This is row-sizer/cache and table-operation evidence, not real scrolling, rendered-window performance, idle CPU or frame pacing.

`MessageListPlan` is a pure old/final-coordinate plan. Unique surviving IDs must retain relative order. Removed rows use old indexes, inserted/reloaded rows use final indexes. Final items are published before a single AppKit begin/end structural transaction; targeted reload and height invalidation follow it. Equality includes grouping flags, so affected surviving grouping neighbors reload. Pending-to-echo identity replacement is remove/insert. Day separators participate in the same identity plan. Full reload remains for channel changes, explicit `.reload` resets, duplicate identities, reordered surviving identities, and same-revision density/layout changes. Context/profile-only changes refresh visible views and invalidate heights; context changes delivered alongside timeline revisions refresh all surviving rows.

Height entries retain only stable row ID, local row version, density and width plus height; they never retain a TimelineItem/message in a key. Each identity owns at most one current entry, overwritten on a width change, plus at most one stale height during live resize. Row changes/deletions prune obsolete versions and stale entries; full resize completion drops stale heights. Duplicate-ID fallback disables height-cache reuse. Spoiler reveal invalidates both height sets and preserves the anchor or pinned bottom. The measuring hosting controller returns to EmptyView after each measurement, and the table delegate clears removed/offscreen hosting cells before AppKit retains them for reuse; viewFor installs the next row. These paths do not retain an obsolete hidden media row. This does not impose any timeline/media budget or prove all SwiftUI/AppKit reuse storage has released its allocations.

Anchoring retains the surviving row and its offset; when that row is deleted, the next surviving old row (otherwise a previous row) supplies the anchor. Only messages count: a day separator survives in every window of the same day but says nothing about the position. If no message survives, the list shows the newest one. Document-edge clamping, short conversations and changed geometry can prevent exact offsets. `MessageListOpenStabilityTests` hosts the list in an off-screen window and follows where rows are drawn while pages, live messages and height changes arrive. The other tests exercise unwindowed AppKit counts and geometry; none covers live-resize gestures, light/dark appearance or media flicker. Those remain manual verification work; no app/browser/window launch, private data, network, Keychain or user-cache inspection was performed.

Validation after integration with the independent retention/media working-tree changes: both Swift packages built; PaneCordCore reported 5 passing tests (2 opt-in network checks skipped), and the complete app suite passed 124 tests in 23 suites. The final app build/test used `--scratch-path /tmp/panecord-b6a-incremental-build` to avoid other agents' SwiftPM locks. The 1,000-edit controller test yields periodically so it does not starve unrelated MainActor session tests. An earlier concurrent intermediate full-suite run had retention/session failures; the final complete run passed. Existing CLT linker-path and Text concatenation deprecation warnings remain. `git diff --check` passed. No Rust/FFI or generated bridge change was made by this step; no commit, push or subdelegation was performed.

Final repeat after hosting-cell cleanup and the explicit cap override, using the same workload with only a separate SwiftPM scratch directory:

```sh
PANECORD_PERF_BASELINE=1 /usr/bin/time -l ./scripts/swiftw test --package-path app --scratch-path /tmp/panecord-b6a-incremental-build --filter PerformanceBaselineTests
```

```text
B6_PHASES reactionMutation=0.340051834 seconds tableUpdates=1.485757083 seconds
B6_TEST_PROCESS peakRSSBytes=206962688
B6_BASELINE messages=10000 batches=3 changes=300 elapsed=31.882986584 seconds rowInsertion=0 rowRemoval=0 rowReload=3 tableDiff=3 consume=0 timelineCommit=4 tableUpdate=4 tableReload=1 visibleReload=0 heightCalculation=500
```

All 3 baseline tests passed. The counter result is unchanged from the exact-script run. Build was 0.38 s; outer wall time 34.21 s and maximum RSS 207,011,840 bytes describe SwiftPM/test scope, not app memory. Concurrent independent work makes elapsed/RSS observations unsuitable for a controlled performance claim.

## Integrated memory changes after these measurements

The independent retention/media batches now cap normal timelines at 1500 sent rows and target eight retained channels with delivery/in-flight exceptions; the 10k harness explicitly overrides that cap. The decoded cache target is now 64 MiB with a separate 64 MiB animation lease budget. See timeline-retention.md and media-budget.md. Historical 192 MiB/uncapped notes above describe the original baseline, not current production defaults. These changes do not establish a total-process memory bound.
