# Message context around a snowflake

`pc_http::HttpClient::messages_around(channel: u64, around: u64, limit: u32)` fetches one authenticated page from `GET /channels/{channel}/messages?limit=…&around=…`. It clamps the requested limit to 1–100 and returns messages in ascending snowflake order. The server may return fewer messages, and callers must not assume the target is present or that the result is centered exactly.

The existing `messages(channel, before, limit)` API remains unchanged and rejects limits outside 1–100. A private cursor enum makes `before` and `around` mutually exclusive. Both methods use the same request path, cancellation, invalid-response breaker and rate limiter; no new transport retry policy is introduced.

This is an HTTP primitive only. Search and pins navigation, opening threads, merging the page into a timeline, scrolling and highlighting are future integration work. The tests use synthetic transport responses; no live account behavior has been verified.
