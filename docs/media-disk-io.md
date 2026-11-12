# Media disk I/O ordering

B6b moves MediaPipeline's disk reads, directory creation, atomic writes, metadata touches, trim and purge to its dedicated utility serial queue. No filesystem operation holds the lifecycle NSLock. Decoded cache/animation budgets, download-slot continuations, per-consumer cancellation, signature refresh and remote-playback policy are unchanged. Reads use copied Data rather than explicitly memory-mapped Data, avoiding a returned mapping tied to an unlinked cache file.

## Lifecycle contract

`beginAccount()` and `endAccount()` remain synchronous. Under the short lifecycle lock, teardown invalidates the generation, cancels consumers, clears memory/signatures and detaches its disk namespace. **Return means logical invalidation, not completed disk deletion.** Each begin allocates a fresh opaque namespace; no legacy directories or crash leftovers are scanned, imported or deleted. Directory creation is lazy on the disk queue.

Disk submission and purge submission share the lifecycle lock; actual I/O never does. Thus an old operation either submits before invalidation (and its purge follows it on the serial queue), or fails ownership validation without submitting. A queued read/write checks ownership again before I/O. An operation already executing may finish after logical logout, but its queued purge follows it, and ownership/cancellation checks reject its result. No old operation can be submitted behind its purge or recreate bytes after that purge completes. Read results are checked after I/O and again before delivery. Expiration is checked before disk submission and again before a queued read executes; expired hits are rejected before delivery. A canceled consumer also suppresses its queued cache write. Save consumers retain their existing generation rejection.

New sessions have independent namespace ownership and cannot read old bytes. Their disk operations can wait behind old physical I/O on the shared serial queue; their synchronous lifecycle and memory lookups do not wait for that I/O. `waitForDiskOperations()` is an internal completion barrier for work submitted before the barrier; it does not invalidate a session or imply completion of future submissions.

Deinitialization schedules best-effort removal of only the currently owned namespace. Filesystem deletion failures, abrupt process exit and an indefinitely blocked filesystem operation can leave bytes on disk. No successful-deletion guarantee is made. There is no root scavenger. Queued operations and the existing detached download tasks retain the pipeline until completion; an injected/uncooperative downloader or blocked I/O can delay deinitialization and resource closure. URLSession invalidation and broader transport resource ownership remain unresolved/outside this change.

## Offline regression coverage

`MediaDiskConcurrencyTests` uses unique temporary roots, synthetic download bytes, an internal fake backend (`MediaDiskStore`) and semaphore gates synchronized with async continuations. Backend factories must only construct an object; filesystem work belongs in backend methods called by the disk queue. No sleeps or elapsed-time assertions are used. Gates cover logout before queued write execution, logout during read completion, a running write followed by purge, independent new-session data, expiry before disk access, and cancellation of a queued write. Lifecycle calls execute before opening the gate, so moving I/O back under the lifecycle lock prevents the tests from progressing.

Existing `MediaPrivacyTests` filesystem assertions immediately following begin/end predate asynchronous cleanup. Integration must add `await pipeline.waitForDiskOperations()` before inspecting completed directory cleanup and materialize a new namespace with a valid read if asserting directory creation; begin alone no longer creates a directory. This file was outside this implementation agent's ownership and was not edited.

Targeted command:

```sh
./scripts/swiftw test --package-path app --scratch-path /tmp/panecord-media-disk-build --filter 'MediaDiskConcurrencyTests|MediaBudgetTests'
```

No app/browser launch, network/account/Keychain/live-cache operation, screenshot, Rust/FFI build, generated binding edit, commit or push is part of this verification. Root integration owns combined checks.

Validation: the targeted command passed all 10 tests (5 disk concurrency and 5 existing media budget tests). The app build passed in the dedicated scratch directory. Existing CLT framework search-path warnings remain; no elapsed-time or RSS improvement is claimed.

Compatibility check: the unchanged `MediaPrivacyTests` run failed at line 33 (`directories.count` was 0 instead of 1), then its unconditional `directories[0]` access trapped. The run therefore did not complete the suite. Root must adapt the old eager-creation/synchronous-deletion assertions as described above before final combined validation.

Root integration adapted MediaPrivacyTests to lazy namespace creation and awaited the explicit disk barrier before physical cleanup assertions. All 15 privacy/budget/disk concurrency tests passed; no sleep-based cleanup expectations remain. The earlier failed compatibility run above is preserved as history.
