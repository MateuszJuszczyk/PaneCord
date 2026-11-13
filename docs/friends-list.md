# Friends list contract

The Home Friends view is read-only. It reads one local relationship snapshot, including an optional kind, nickname and known user profile. Missing users remain visible by ID; missing and future kinds appear under Other. Presence is shown only when known. Profiles are available only for known users, and IDs can be copied. No relationship mutations or DM creation are offered.

Relationship gateway dispatches invalidate the account projection; user and presence changes also refresh the snapshot. A generation invalidates in-flight reads on reset, logout and newer refreshes. The snapshot is local and does not establish completeness or require a network request. Runtime appearance and live-account behavior require separate manual verification.

Integration checks: 234 app tests passed, including session-driven AccountInvalidated refresh, reset with a held snapshot and production sign-out cleanup. Rust fallback classification tests explicitly retain broad invalidation for RELATIONSHIP_ADD/UPDATE/REMOVE; 30 FFI tests and strict scoped Clippy passed. These seam tests do not constitute a full wire-to-view gateway test. Initial loading is distinguished from an empty list; Friends suppresses the conversation inspector and closes message search. Native UI/clipboard interaction remains unverified.
