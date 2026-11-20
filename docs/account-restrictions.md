# Account restrictions

Discord answers a few writes with a JSON `code` that means something more
specific than "rejected". Two of them are worth their own error, because the
generic `HTTP 403` sentence tells the user nothing they can act on:

| Code | Meaning | Reported as |
|---|---|---|
| `40003` | Opening direct messages faster than the service allows | `Error::OpeningDmsTooFast { retry_after_ms }` |
| `50007` | The recipient does not accept messages from this account | `Error::NotMessageable` |

Every other code stays `Error::Http { status, code, message }`. The mapping is
`pc_http::restrictions::Restriction::from_code`, and it is the only place a code
becomes a variant.

## The hold

Reporting the error is half of it. A retry loop that keeps opening DMs after a
`40003` makes the restriction worse, so `HttpClient` remembers what the service
said and refuses the next attempt locally, before any request is made:

- **`40003`** holds `POST /users/@me/channels` until the delay expires. The
  delay is the service's own `retry_after` when it sent one, clamped to
  `MAX_OPENING_HOLD` (one hour). Without a usable delay the hold is
  `OPENING_HOLD` (ten minutes) — a local, conservative choice, because the
  service documents none.
- **`50007`** remembers the conversation. A later `POST /channels/{id}/messages`
  to that conversation is refused without a request. The list is bounded at
  `MAX_UNREACHABLE` (64) and drops the oldest first.

Reads are never held. A `50007` on a read says nothing about a write, and a
`40003` cannot come from one. A hold expires on its own; nothing has to clear it,
and `Restrictions::clear` exists for a fresh session.

The hold is per `HttpClient`, so signing out and back in starts clean.

## What the user sees

`pc_ffi` maps both variants to `CoreError::NotMessageable` and
`CoreError::OpeningDmsTooFast { retry_after_ms }`, and `ServiceErrorMessage`
turns them into `error.notMessageable` and `error.openingDmsTooFast`. The second
takes the remaining hold in whole minutes, rounded up, so a hold of one second
reads as one minute rather than zero.

## Limits

- Nothing here is verified against a live account. The codes, the route shapes
  and the delay field come from Discord's documented error list; the fixtures
  are synthetic.
- Only two codes are mapped. `40002` and `40004` (account-wide verification
  refusals) are not, because this client has no way to resume a restricted
  account and latching every route would be worse than reporting the rejection.
- The hold is not persisted, so a restart forgets it.
- `50007` is remembered per conversation, not per user, so opening a new DM with
  the same person is not refused locally — the service answers again.
