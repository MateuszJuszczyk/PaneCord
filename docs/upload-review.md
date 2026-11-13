# Upload integration review — d11891a

## P2 — A history snapshot can confirm an upload while its request later reports failure

**Code verified; not reproduced by running a test.** In `app/Sources/PaneCordKit/Stores/ChannelTimeline.swift:197`, `merge(page:baseline:)` replaces an optimistic row with a matching sent row by nonce, but does not add that nonce to `confirmedNonces`. `commit` then removes the timeline's retry payload for the now-sent row (`ChannelTimeline.swift:476`). The in-flight request correctly continues to hold its lease.

Event ordering: (1) an upload POST is held after the server creates the message; (2) a latest-history refresh returns that message with the same nonce before the POST completes; (3) the refresh replaces the sending row with the sent row; (4) the POST fails or is cancelled. Unlike a gateway confirmation, the snapshot has not populated `confirmedNonces`, so the catch path at `ChannelTimeline.swift:455` sets `lastError` and returns `false` even though the sent row is present. For a reply, `ChatView.swift:386` consequently does not complete the reply state, so a subsequent send can unintentionally retain the old reply. This ordering requires the history response to include the nonce. A targeted regression should hold the POST, return a matching sent row from a history refresh, then fail the POST and assert success, no send error, and correct reply completion.

## Review scope and verification

Reviewed the budget and lease lifetime, timeline retry and gateway paths, composer and attachment draft ownership, session teardown, mock and typed bridge upload paths, and existing upload and attachment draft regression tests against `docs/attachment-integration.md`. The existing held-request gateway test covers an echo, not a matching history snapshot. No tests were run; the finding is derived from the code paths above. No app, account, network, Keychain, or user files were accessed.

## Resolution

Root added a held-POST regression that confirms the nonce through latest history, then fails the POST. Before the fix it failed on the send result, error state and uncleared reply. History merging now records an in-flight nonce confirmation before replacing the optimistic row. The request-owned file lease remains accounted until the held request finishes. Final verification is recorded with the fix.

Verification after the fix: the combined full Swift suite passed 201 tests; the final affected suites passed 15 tests after the latest switcher search refinement. Native UI and live account behavior were not exercised.
