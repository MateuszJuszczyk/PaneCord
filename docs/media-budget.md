# B6b media ownership and budgets

This batch changes only MediaPipeline, MessageMedia and dedicated synthetic tests.

- Decoded NSCache target is 64 MiB (an eviction target, not a hard process-memory cap).
- All production decoders share a separate 64 MiB animation-frame reservation budget. A decoded animation owns leases for its frames; cache eviction alone cannot release reservations while a row/viewer still owns that decoded image. The last decoded owner releases them. Decoder tests inject an isolated budget.
- The 4096-pixel thumbnail maximum remains. An animation whose decoded frames take at most 6 MiB, such as an emoji, keeps all of them; each frame reserves capacity before it is decoded. A larger animation, or one that finds no capacity, is an `AnimationStream`: it keeps the encoded file and decodes one frame at a time while it is on screen, so it always moves and never falls back to a still. First-frame/static thumbnails, encoded data, ImageIO scratch and Core Animation/framework copies are outside the animation budget. This is not a total RSS bound.
- Coalesced image requests register individual consumer IDs. Cancellation removes only that caller; removing the last caller cancels the shared task and its tracked byte task. Completion cleanup checks load identity, so an old cancelled load cannot remove its replacement. Cancelled callers of a still-shared task return nil when that task completes.
- A pipeline-wide four-download limit covers images, raw Save requests and retries, including injected downloads. Pending work waits in a cancellation-aware FIFO continuation queue, without polling timers; it holds no network permit or downloaded payload. The limit is injectable for deterministic tests. The application uses the shared pipeline. This does not cap the number of pending request metadata/tasks or rewrite byte buffering.
- Warning/critical memory pressure purges this pipeline's decoded cache. Leases held by active consumers remain charged. RemoteImage clears stale loaded state on request changes/disappearance; dismantling the native media layer removes its frames and image ownership.

Session-generation validation, expiry before cache access, refresh/URL/redirect policy, disk-write/purge serialization and lazy spoiler mounting remain in place. Remote playback remains disabled. Synchronous disk I/O under the lifecycle lock and chunked transport buffering remain follow-up work.

## Checks

All checks use `/tmp/panecord-media-budget-build`, no build-core, generated-binding edits, app/browser launch, screenshots, credentials, Keychain, live cache inspection or network. Tests use fake downloaders, synthetic GIF/PNG data and an exclusively owned UUID temporary directory; they do not clear or change the shared cache.

- Existing MediaPrivacyTests: 5 passed, including expired disk access, session switch during uncooperative download and purge/no late repopulation.
- New MediaBudgetTests: 4 passed, covering one of two consumers cancelled, last consumer and session teardown cancellation, two-permit download bound with cancelled queued work, shared animation budget saturation/still fallback and last-owner release.
- `./scripts/swiftw test --package-path app --scratch-path /tmp/panecord-media-budget-build --no-parallel`: passed, 124 tests in 23 suites, one opt-in public-network test skipped. Log: `/tmp/panecord-media-budget-final-tests.log`.
- An earlier full parallel app run compiled successfully but reported 10 issues, including session-restore assertions, during concurrent synthetic baseline work. The serial pass does not establish the cause of those failures; no unrelated files were changed to address them.
- `./scripts/swiftw test --package-path app/PaneCordCore --scratch-path /tmp/panecord-media-budget-build/core`: passed, 5 tests including 2 opt-in network skips.
- Explicit app and PaneCordCore builds passed. Existing CLT linker search-path and Text concatenation deprecation warnings remain.
- Owned-file `git diff --check`: passed.

No commits or pushes. Root integration should reconcile the shared architecture/status/performance documents; this agent intentionally leaves them untouched. Native layer/framework memory behavior and actual memory-pressure delivery were compiled/reviewed, not exercised in an application window.

Root integration additionally replaced permit polling with a cancellation-aware FIFO continuation queue. Targeted privacy/budget tests passed after that change; an added queued-consumer regression verifies that releasing a permit starts the next download without exceeding concurrency.

Until 2026-12-29 an animation that found the 64 MiB frame budget used up became a still picture, and stayed one while it was cached. A few GIFs uploaded by other people were enough to use it up. `GIFEmbedTests` covers twelve large GIFs at once, the frames a stream returns, and that a stream stops when its view leaves the window.
