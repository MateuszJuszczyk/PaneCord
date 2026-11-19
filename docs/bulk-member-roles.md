# Bulk member role actions

Discord has no bulk role route. The client applies one role to many members by issuing one
call per member against the dedicated single-role routes, and reports which members were
refused instead of stopping at the first error.

## Core

`core/crates/pc-http/src/lib.rs`:

```rust
impl HttpClient {
    pub async fn add_guild_member_role(&self, guild: u64, user: u64, role: u64) -> Result<(), Error>;
    pub async fn remove_guild_member_role(&self, guild: u64, user: u64, role: u64) -> Result<(), Error>;
}
```

| | |
|---|---|
| Add | `PUT /guilds/{guild}/members/{user}/roles/{role}` |
| Remove | `DELETE /guilds/{guild}/members/{user}/roles/{role}` |

Both answer `204` with no body, so the caller learns nothing about the member's resulting
role set. All three ids are validated before the path is built; a zero is `Error::InvalidId`.

These routes exist alongside `modify_guild_member`, which replaces the whole role list. The
dedicated route is the right one for a single-role change: a full-list replace computed from
a stale read would drop a role someone else added in between.

## FFI

```rust
impl PaneClient {
    pub async fn add_guild_member_role(&self, guild: u64, user: u64, role: u64) -> Result<(), CoreError>;
    pub async fn remove_guild_member_role(&self, guild: u64, user: u64, role: u64) -> Result<(), CoreError>;
}
```

No record crosses the boundary — both return nothing.

## App

- `DiscordClientService.addGuildMemberRole(guild:user:role:)` and
  `removeGuildMemberRole(guild:user:role:)`, with throwing defaults.
- `CoreDiscordClient` guards all three ids and forwards.
- `MockDiscordClient` resolves the role from the guild's role list and rejects an unknown
  member or role. The mock's world is immutable, so the change is not persisted there; the
  model's own cache is the source of truth after a write.
- `AppModel.addRole(_:to:)`, `removeRole(_:from:)` and `applyRole(_:to:adding:)`. The bulk
  form loops over the members, keeps going after a failure, and returns a `BulkRoleResult`.
- `BulkRoleResult` carries `succeeded`, `failed`, `isComplete` and `attempted`.
- Because the routes answer with no body, `AppModel` folds the change into `membersByGuild`
  and `memberPresentation` itself, re-sorting by role position.
- `MemberListView` gains a selection mode: a checkmark button in the search row, a checkbox
  per row, a bulk bar with **Add role** / **Remove role** menus and **Clear**, and a result
  line. A member the service refused stays selected so the failure is visible. Selection is
  only offered when `assignableRoles(guild:)` is non-empty, i.e. when the account can
  actually change a role.

## Tests

| Suite | Count |
|---|---|
| `pc-http` `single_member_role_routes_use_the_expected_wire_contract` | 1 |
| `pc-ffi` `single_member_role_routes_reach_the_dedicated_paths` | 1 |
| `BulkRoleTests` (Swift) | 10 |

The Swift suite covers the mock's accept and reject paths, the model's fold in both
directions, idempotence of a repeated add, a fully successful bulk apply, a bulk apply with
one refusal (asserting the loop continued and the refused member was left untouched), a bulk
remove, an empty selection, and the result value's shape.

## Not verified

- The selection UI was never seen on screen — screen capture is unavailable in this
  environment, so the checkbox column, the bulk bar's layout and the row highlight are
  unconfirmed by eye.
- Nothing ran against a live Discord account. The routes are asserted against fake
  transports only.
- The bulk apply is sequential, not concurrent. A large selection issues one request at a
  time, so it is bounded by the rate limiter rather than by parallelism; there is no
  progress indicator beyond a spinner.
- There is no bulk nickname, timeout, kick or ban. Only roles are covered.
- A refusal sets `memberLoadError`, which is the same surface the member list already uses
  for a failed load, so a bulk failure and a load failure look alike.
