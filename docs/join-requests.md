# Guild join requests

`GET /guilds/{guild}/requests`, `GET|PATCH|DELETE /guilds/{guild}/requests/{request_id}` —
the people waiting for approval to join a guild that requires it. Nothing in the client
touched these routes before, so a guild with "Require approval to join" had no moderation
surface at all.

## Core

### `pc-http`

```rust
pub struct JoinRequestFormResponse {
    pub field_type: String,   // TERMS, TEXT_INPUT, PARAGRAPH, MULTIPLE_CHOICE
    pub label: String,
    pub values: Vec<String>,
}

pub struct GuildJoinRequest {
    pub id: String,                                  // opaque, not a snowflake
    pub guild_id: Option<Snowflake>,
    pub user_id: Option<Snowflake>,
    pub created_at: Option<String>,
    pub actioned_at: Option<String>,
    pub actioned_by_user_id: Option<Snowflake>,
    pub interview_channel_id: Option<Snowflake>,
    pub application_status: String,                  // SUBMITTED, APPROVED, REJECTED
    pub form_responses: Vec<JoinRequestFormResponse>,
    pub user: Option<pc_model::User>,
}

pub enum JoinRequestStatus { Submitted, Approved, Rejected }   // wire: SUBMITTED/APPROVED/REJECTED
pub enum JoinRequestAction { Approve, Reject }                 // wire: APPROVED/REJECTED
pub const MAX_JOIN_REQUESTS: u32 = 100;

pub async fn guild_join_requests(&self, guild: u64, status: JoinRequestStatus,
                                 limit: Option<u32>, after: Option<&str>) -> Result<Vec<GuildJoinRequest>, Error>;
pub async fn guild_join_request(&self, guild: u64, request: &str) -> Result<GuildJoinRequest, Error>;
pub async fn action_guild_join_request(&self, guild: u64, request: &str,
                                       action: JoinRequestAction) -> Result<GuildJoinRequest, Error>;
pub async fn delete_guild_join_request(&self, guild: u64, request: &str) -> Result<(), Error>;
```

The request id is an opaque string, not a snowflake, so it stays a `String` end to end.
`validate_request_id` accepts only ASCII alphanumerics plus `-` and `_`, up to 64 characters,
and rejects anything else rather than escaping it into the path — the same approach the
invite routes take with their codes.

Validation, all before transport:

| Rule | Error |
|---|---|
| guild id zero | `InvalidId` |
| `limit` zero or above 100 | `InvalidLimit` |
| request id empty, over 64 characters, or outside the URL-safe set | `InvalidId` |

`application_status` stays a `String` on the record rather than an enum, because Discord
sends a word this client should not have to keep in step; `JoinRequestStatus::parse` turns it
into a value where the client needs one.

## FFI

```rust
pub struct JoinRequestFormResponseView { field_type: String, label: String, values: Vec<String> }

pub struct GuildJoinRequestView {   // uniffi::Record
    id: String, guild_id: Option<u64>, user_id: Option<u64>,
    created_at: Option<String>, actioned_at: Option<String>,
    actioned_by_user_id: Option<u64>, interview_channel_id: Option<u64>,
    application_status: String,
    form_responses: Vec<JoinRequestFormResponseView>,
    user: Option<AccountUser>,
}

pub enum JoinRequestStatusView { Submitted, Approved, Rejected }   // uniffi::Enum
pub enum JoinRequestActionView { Approve, Reject }                 // uniffi::Enum

impl PaneClient {
    pub async fn guild_join_requests(&self, guild: u64, status: JoinRequestStatusView,
                                     limit: Option<u32>, after: Option<String>) -> Result<Vec<GuildJoinRequestView>, CoreError>;
    pub async fn guild_join_request(&self, guild: u64, request: String) -> Result<GuildJoinRequestView, CoreError>;
    pub async fn action_guild_join_request(&self, guild: u64, request: String,
                                           action: JoinRequestActionView) -> Result<GuildJoinRequestView, CoreError>;
    pub async fn delete_guild_join_request(&self, guild: u64, request: String) -> Result<(), CoreError>;
}
```

`GuildJoinRequestView` derives only `Clone` and `uniffi::Record`: it carries an `AccountUser`,
which has no `Debug` or `PartialEq`, so the record cannot derive them either. The Rust tests
assert on fields instead of comparing records.

## App

- `JoinRequestFormResponse`, `JoinRequestStatus`, `JoinRequestAction` and `GuildJoinRequest`
  in `DiscordClientService.swift`. `GuildJoinRequest` adds `status` (the parsed value),
  `applicantName` (display name, then username, then `#id`, then a localized fallback) and
  `isPending`.
- Four protocol methods with throwing defaults.
- `AppModel.joinRequestsByGuild` is keyed by guild and then by status, so switching the
  segmented control shows a cached page instead of refetching. `loadJoinRequests(guild:status:)`
  reads one page, `decideJoinRequest(_:guild:action:)` folds the answer and moves the row from
  the waiting page into the decided one, and `deleteJoinRequest(_:guild:)` drops it from every
  page.
- `JoinRequestsView` — 640 wide, a 340-point list, a segmented status picker, one row per
  request with the applicant, a status badge, the creation time and, once decided, the
  decision time. A pending row carries **Approve**, **Reject** and **Withdraw**; the form
  answers collapse behind a "Show N answers" toggle so a long application does not push the
  list apart.
- `SidebarSheet.joinRequests(Snowflake)` and a **Join Requests…** entry in the server menu,
  next to Membership Screening.

## Tests

| Suite | Count |
|---|---|
| `pc-http` | 5 new |
| `pc-ffi` | 3 new |
| `JoinRequestTests` (Swift) | 17 |

The FFI tests use a `JoinRequestHttp` fixture that answers a list, a single request, an
approval and a `204` delete, so the whole round trip is exercised without a network.

## Not verified

- The sheet was never seen on screen — screen capture is unavailable in this environment, so
  the layout, the segmented picker and the answer toggle are unconfirmed by eye.
- Nothing ran against a live Discord account. The routes, the validation and the projection
  are exercised only against fake transports and the mock.
- The mock seeds three waiting and one approved request on the first guild in the rail and
  none elsewhere, so the empty state is reachable; a created guild has no requests.
- Paging is implemented in the core and the mock but the sheet always reads the first page,
  so a guild with more than 100 requests in one status shows only the first hundred.
- The sheet does not show the interview channel, the deciding moderator's name, or the
  applicant's avatar.
