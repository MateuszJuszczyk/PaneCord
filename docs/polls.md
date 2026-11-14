# Read-only polls

Message and forwarded-snapshot wire models in `pc-model` carry poll questions, answers, emoji, expiry, layout and optional results. Partial updates distinguish missing, null and value. Missing results retain previously known results; explicit null clears them. The message cache uses its snapshot tickets so late REST responses cannot replace a newer gateway update or revive a reset session.

FFI carries bounded-message poll JSON into Swift `Message` and `ForwardedMessage`. `PollView` is used in ordinary and forwarded message bodies. It displays the question, answers, known counts, the current user's vote, single/multiple selection and expiry/finalization metadata. Missing results or missing answer counts remain unavailable rather than becoming zero. Unknown layouts retain their identifier as a fallback. Custom emoji currently show their names, without images.

Voting is explicitly unavailable. Creation, voting, withdrawal and ending polls require a confirmed user-session mutation contract before enabling controls. There is no separate poll-vote gateway-event projection yet: counts update when a message snapshot/update supplies results, so active counts can be stale. This is read-only presentation, not full poll support.

Primary references: [poll resource](https://docs.discord.com/developers/resources/poll), [polls FAQ](https://support.discord.com/hc/en-us/articles/22163184112407-Polls-FAQ), [gateway events](https://docs.discord.com/developers/events/gateway-events). Developer documentation alone does not establish user-session mutation support.

Offline coverage includes missing/null/zero results, cache snapshot versus gateway/reset, FFI serialization, Swift decoding and message/forward mapping. No account, application runtime or visual verification was performed. See the integration report in `status.md` for final gate results.

Integrated checks: full Rust workspace 188 tests; strict all-target/all-feature Clippy; 241 app Swift tests; five credential-free PaneCordCore tests (three opt-in network tests skipped); build-core with a nondefault target directory; Rust formatting and diff whitespace checks passed. Swift tests do not establish native appearance or live poll interoperability.
