# Create a thread from a message

The bridge exposes one explicit mutation. Given a confirmed guild text (type 0) or announcement (type 5) parent and a message in that parent, Swift calls:

```swift
let thread = try await client.createThreadFromMessage(
    parent: parentID, parentKind: parentKind, message: messageID,
    name: name, archive: nil, slowmode: nil
)
```

`archive` is an optional UInt16 duration in minutes (60, 1440, 4320 or 10080); `slowmode` is an optional UInt32 in seconds (0–21600). IDs must be nonzero and name must contain 1–100 Unicode scalars. The HTTP layer validates these before sending. No request is made to resolve context or permissions; the server remains authoritative. Do not infer a valid parent from unknown type, or use a thread, forum, media channel or DM.

Before future UI integration, confirm the selected guild, parent, parent kind and message relationship from current context. Fence completion against session/reset and selection generations, cancellation, and changes to the originating message or parent. Suppress duplicate pending actions. Treat the returned AccountChannel as the server response, refresh authoritative lists as appropriate, and do not fabricate membership or automatically join. A 429 or transport failure is not replayed; reconcile an ambiguous outcome before a user-initiated retry. No live account behavior has been verified.

## Integrated message action

The message context menu now opens a native name-entry sheet for a loaded, sent message in the selected text/announcement parent. Core validates that parent context and the returned thread's parent/guild/type. AppModel bounds creation status to 500 messages per selection, suppresses duplicate pending or already confirmed creation, and fences completion by session/reset, selection, cancellation and the source message still being loaded. Local pending messages, DMs, forum/media and existing thread parents are not admitted.

Only a confirmed server response is stored as a created thread. Creation neither joins nor navigates; Open thread is a separate explicit action. Errors offer no automatic retry and explain that the user should check the thread list before trying again because the outcome can be ambiguous. Source-message deletion or changing context cannot publish a late result. Mock creation is reflected in its active thread list without inventing a joined flag. No app runtime/visual or user-account verification was performed.

Integrated offline verification: 195 Rust workspace tests and strict all-target/all-feature Clippy; 251 app Swift tests, including four creation tests for confirmed response/no implicit join or navigation, invalid context/name, duplicate pending/error without replay and reset/selection/cancellation/deleted-origin races. Binding generation, formatting and whitespace checks passed. Native appearance and user-session endpoint behavior remain unverified.
