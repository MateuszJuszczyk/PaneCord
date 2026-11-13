# Message jump review

Reviewed commit `ffffbc2` against `docs/message-jump.md` on current main `f4f43f5`. Findings below follow the code paths; no account, network, Keychain, or app window was used.

## Findings

- **P1 — A failed return to latest leaves old context accepting live messages.** `app/Sources/PaneCordKit/Stores/ChannelTimeline.swift:95` clears `contextTarget` before the latest-history request succeeds, while `:174` only reports a request failure. If the request fails after a successful jump, the old context remains displayed but `apply` no longer filters unrelated live upserts (`:309`), and the composer is enabled. New messages can therefore be appended across the unknown gap. Keep the context isolation in force until the latest window has been successfully installed; make failure retryable without presenting the old window as latest.

- **P1 — Updates to rows first appearing in an in-flight around page can be lost.** At `app/Sources/PaneCordKit/Stores/ChannelTimeline.swift:309`, an upsert received while the around request is pending is discarded unless the row was already in the previous window, is the target, or matches a pending nonce. If another message in the requested page is edited during that request and the response contains its older version, `merge` has no newer row to preserve and installs stale content. Preserve relevant in-flight mutations until the response is reconciled, without admitting unrelated live rows to the context window.

- **P2 — An older search selection can override a newer one in the same channel.** `app/Sources/PaneCordKit/Stores/AppModel.swift:534` awaits channel navigation, but `:535` checks only the selected channel, not the navigation generation or the selected result. For example, select result A in another channel; while `select` is awaiting activation or member loading, select result B in that same channel. B starts its jump immediately because the channel is already selected; when A's navigation resumes, A starts a newer timeline jump and supersedes B. Guard the full result-navigation operation with a request generation so the latest user choice wins.

## Verification limits

These findings are derived from the current code and concrete event orderings; no runtime reproduction was performed. The native table's rendered scroll position, two-second selection appearance, keyboard focus, and VoiceOver behavior remain unverified without an app window. Existing offline tests were inspected, but no test suite was run for this review.

## Follow-up

Root implemented the two timeline fixes with regressions for failed return/retry, in-flight edits outside the previous window, and bounded mutation overflow. Validation results are recorded in the implementation report. The search-navigation generation fix is assigned to the agent already editing AppModel; it is not claimed fixed by this timeline batch.

Validation: all 10 MessageJumpTests passed in the combined working tree. The full app run executed 170 tests and reported four failed expectations in SessionTests and ChannelNavigationTests while the separate account-delta integration was present; it is not recorded as a green full-suite run. Initial builds also encountered concurrent binding generation and a corrected local Swift declaration error.

The P2 search navigation fix is now implemented with a request generation. An offline regression holds the first result's channel activation, selects a second result in that channel, and verifies that only the second jump starts. The full app suite passed 172 tests, including this regression and all 10 MessageJumpTests; no app window was opened.
