# Bulk member moderation

Discord has no bulk route for a nickname, a timeout, a kick or a ban. Each is one call per
member, so the client loops and reports which members the service refused instead of
stopping at the first error. This is the same shape as [bulk member roles](bulk-member-roles.md).

## Routes

| Action | Route |
|---|---|
| nickname | `PATCH /guilds/{guild}/members/{user}` with `{"nick": "…"}` or `{"nick": null}` |
| timeout | `PATCH /guilds/{guild}/members/{user}` with `{"communication_disabled_until": "…"}` |
| kick | `DELETE /guilds/{guild}/members/{user}` |
| ban | `PUT /guilds/{guild}/bans/{user}` |

All four already existed for a single member; nothing new was added to the core. The bulk
path is app-side only.

## Permissions

The member list offers a bulk action only when the signed-in member holds the matching
permission, read from the guild role bitfield:

| Action | Permission |
|---|---|
| nickname | `MANAGE_NICKNAMES` (1 << 27) |
| timeout | `MODERATE_MEMBERS` (1 << 40) |
| kick | `KICK_MEMBERS` (1 << 1) |
| ban | `BAN_MEMBERS` (1 << 2) |

`AppModel.moderationPermissions(guild:)` returns a `ModerationPermissions` value with one
flag per action. Channel overwrites are not consulted, for the same reason
`canInviteToSpeak` does not: the app caches no overwrites. A member granted a permission by
a channel overwrite alone will not see the action.

The four permissions are also new rows in the roles sheet's permission editor, which
previously could not grant any of them.

## The result

```swift
public struct BulkModerationResult: Equatable, Sendable {
    public var succeeded: [Snowflake]
    public var failed: [Snowflake]
    public var isComplete: Bool     // failed.isEmpty
    public var attempted: Int       // succeeded.count + failed.count
}
```

A member the service refused stays selected in the list, so the failure is visible rather
than silently dropped. The signed-in member is never a target: their own id is counted as a
failure without a call, because Discord refuses self-kick and self-ban anyway.

## The sheet

The member list's selection bar gains a **More** menu with **Nickname…**, **Timeout…**,
**Kick** and **Ban**, each shown only when the permission is held.

- **Nickname…** takes a text field. An empty or whitespace-only value clears the nickname.
- **Timeout…** takes a duration from a fixed list (1 min, 5 min, 10 min, 1 h, 1 d, 1 w) or a
  **Clear the timeout instead** checkbox.
- **Kick** and **Ban** only ask for confirmation, because neither can be undone from the
  client.

A nickname and a timeout fold the member record the write returned into both caches, so the
list updates without a second read of the directory. A kick and a ban refresh the member
list once at the end of the loop rather than after every call.

## Not covered

- A reason (`X-Audit-Log-Reason`) on any of the four calls.
- Deleting a banned member's messages: the ban always sends no `delete_message_seconds`.
- Bulk unban, and bulk server-mute or server-deafen.
- Reports, which Discord has no public route for.

## Verification

Offline only. The loop, the permission gate and the partial-failure reporting are covered by
tests against the mock client; no call has been made against a live guild, and the sheet has
not been checked visually.
