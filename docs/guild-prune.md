# Guild prune

A prune removes guild members who have not been seen for a number of days. PaneCord can
count first and then remove, so the sheet can state the consequence before the call.

## Routes

| Call | Route |
|---|---|
| `prune_count(guild, days, roles)` | `GET /guilds/{guild}/prune?days={days}[&include_roles={ids}]` |
| `begin_prune(guild, days, compute_count, roles)` | `POST /guilds/{guild}/prune` |

The `POST` body is `{ "days": N, "compute_prune_count": bool }`, plus
`"include_roles": ["…"]` when roles are given. `include_roles` is a comma-separated list on
the query string and an array of strings in the body.

## Validation, before the transport

| Rule | Failure |
|---|---|
| guild id is zero | `InvalidInput` |
| `days` outside 1..=30 | `InvalidInput` |
| a role id of zero, or a repeated role id | `InvalidInput` |

## Reading the response

`prune_count` returns `0` when the response has no `pruned` key. `begin_prune` returns
`None` in that case, because Discord omits the count when `compute_prune_count` is false and
"zero removed" is a different fact from "not counted".

## Not covered

- `GUILD_MEMBER_REMOVE` events for the removed members; the app does not fold them into the
  member list, so a pruned member stays visible until the next account refresh.
- The `estimated_prune_count` on the guild object.
- Any undo. Discord has none, which is why the sheet confirms with the count and the window.

## Verification

Offline only. The wire contract is asserted against a fake transport and the app against the
mock client, which reports a count but removes nobody from the seeded world. No prune has
been run against a live guild, and the sheet has not been checked visually.
