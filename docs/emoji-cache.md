# B6 bounded inline emoji cache

EmojiStore retains at most 256 sized images and 8 MiB of decoded first-frame pixel cost (bytesPerRow × height), using deterministic least-recently-used eviction. An individual image exceeding the cost budget may be delivered but is not retained. These are store bounds, not process RSS bounds: SwiftUI Text and MediaPipeline can independently retain images. Placeholder storage is capped at 16 point sizes. Inline emoji remain static first frames decoded at the existing 96-pixel request size.

At most 32 EmojiStore loads are registered. Duplicate URL/point-size requests coalesce; reaching that bound cancels the oldest registered consumer before starting a new one. Completion removes the registration on success, failure and cancellation; failures can retry on a subsequent render. Clear and deinitialization cancel registered tasks. Tasks hold the store weakly while awaiting the loader. Production task cancellation releases the existing MediaPipeline consumer through its cancellation handler.

Every lookup compares the stored owner with MediaPipeline.sessionID. A generation change clears local hits and cancels pending consumers. Real requests additionally require MediaPipeline.isCurrent before cache delivery and after asynchronous completion. A late result cannot populate a replacement generation or remove a newer request registration. Explicit local panecord-mock requests retain their account-free behavior. No renderer API, RichText behavior, parsing, or spoiler disclosure path changes; concealed emoji still never reach EmojiStore.

## Remaining lifecycle integration

Root wired `EmojiStore.shared.clear()` into AppSession account teardown, immediately after logical MediaPipeline invalidation. Cached images and pending consumers are released at teardown rather than waiting for another emoji lookup. MediaPipeline teardown cancels pipeline work independently. Without changing view APIs, EmojiStore cannot identify individual offscreen row consumers; pending-budget eviction, session invalidation, clear and deinitialization provide cancellation, but row-disappearance cancellation remains integration work.

## Offline validation

EmojiCacheTests inject synthetic NSImages and suspended fake loaders, with no MediaPipeline instance, disk cache, network, account, Keychain or app/window launch. They cover count/cost limits, LRU eviction, oversized-entry rejection, failure retry, request coalescing, pending limits, explicit teardown, and late completion across a generation switch. Swift scratch output is isolated at /tmp/panecord-emoji-build. No bridge generation or Rust build is required.

Validated with `./scripts/swiftw build --package-path app --scratch-path /tmp/panecord-emoji-build` and `./scripts/swiftw test --package-path app --scratch-path /tmp/panecord-emoji-build --filter 'EmojiCacheTests|SpoilerTests'`: app build succeeded and all 12 tests passed (five emoji tests, seven existing spoiler tests). Owned-file `git diff --check` passed. Existing CLT linker search-path and Text concatenation warnings remain. Root owns final combined checks; no full-suite, Rust/bridge build, live-cache operation, screenshot, commit or push was performed here.
