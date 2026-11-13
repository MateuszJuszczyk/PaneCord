# Account delta consumption

PaneCord opts into narrow account changes on its core client. Other consumers retain the legacy broad invalidation stream. Successfully applied user and presence events with a user ID, and known private-channel events, suppress their overlapping broad invalidation. Member, guild, settings, supplemental and other existing broad invalidations remain; a mixed batch with a broad invalidation takes the broad refresh path. Channel and permission notifications remain independent.

Swift coalesces each batch and reads only displayed known users and, when needed, the ordered private-channel projection once. An `all` user invalidation rereads displayed IDs rather than the account user table. Cached message authors, private recipients, current user and member projections are updated when the core knows the user; missing users are not treated as removals. Batch projection tasks are serialized. Reset clears account projections, invalidates in-flight reads and refreshes the new epoch; older batches are ignored.

Member-list changes retain their broad refresh and do not establish generation correlation for gateway member-list responses. This work does not alter that protocol. Unrecognized dispatches retain the broad fallback; known message and typing dispatches continue on their existing paths. No live account was used for verification.

## Integration and offline validation

A reset invalidates in-flight account reads. If it interrupts bootstrap, bootstrap retries against the current epoch and completes initial navigation. Ordinary account refreshes are tracked separately from resets after selection: member-list selection itself emits a broad invalidation and must not restart bootstrap indefinitely. Search result navigation also has a separate generation, so an older selection held in channel activation cannot start its jump after a newer result is chosen.

The earlier full-suite failures had two causes. Bootstrap could return after an invalidation before selecting a guild; this was a real race. The channel retry fixture expected cached account data after reset, although reset now clears that data; it now restores the account projection before exercising the retry. Held-read tests cover reset during bootstrap and competing search navigation.

Offline validation in this shared working tree: `cargo fmt --all -- --check`, strict `cargo clippy -p pc-ffi --all-targets --offline -- -D warnings`, and `cargo test -p pc-ffi --offline` passed (23 tests). After generating the bridge from the isolated release build, the app Swift suite passed 172 tests, and the PaneCordCore suite passed its three offline tests with two network tests skipped. Both Swift packages also passed explicit builds; the app build reported existing linker search-path and `Text` deprecation warnings. The app suite includes all ten message jump tests. Rust and Swift build caches were under `/tmp`.

No live account, Keychain, network or app window was used. Visual scrolling, accessibility, live gateway behavior and performance remain unverified. Member-list response generation correlation remains separate protocol work. This validation covers the shared tree at the time of the run, including other agents' concurrent changes; it is not a claim about their independent validation.
