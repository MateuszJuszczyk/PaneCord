# Membership screening

Guild membership screening is the form a new member fills in before they can talk.
PaneCord reads and replaces it; it does not render the form to a joining member.

## Routes

| Call | Route |
|---|---|
| `membership_screening(guild)` | `GET /guilds/{guild}/member-verification` |
| `modify_membership_screening(guild, description, fields)` | `PATCH /guilds/{guild}/member-verification` |

Discord has no partial update for this route, so a save replaces the whole form. A field
the caller drops is deleted.

## Shape

```rust
pub enum ScreeningFieldType { Terms, TextInput }   // wire: "TERMS", "TEXT_INPUT"

pub struct ScreeningField {
    pub field_type: ScreeningFieldType,
    pub label: String,
    pub required: bool,
    pub placeholder: Option<String>,   // omitted when absent
    pub choices: Vec<String>,          // omitted when empty
}

pub struct MembershipScreening {
    pub version: u64,                  // read-only; ignored on write
    pub description: Option<String>,
    pub form_fields: Vec<ScreeningField>,
}
```

`version` is what Discord returns and is not sent back. The mock bumps it on every save so
a caller can tell a save landed.

## Validation, before the transport

| Rule | Failure |
|---|---|
| guild id is zero | `InvalidInput` |
| no fields, or more than 5 | `InvalidInput` |
| label blank, over 45 characters, or containing a control character | `InvalidInput` |
| description over 300 characters or containing a control character | `InvalidInput` |
| placeholder over 100 characters or containing a control character | `InvalidInput` |
| more than 10 choices, a blank choice, or a choice over 100 characters | `InvalidInput` |
| a `TERMS` field with a placeholder or choices | `InvalidInput` |

A newline is allowed in the description and in a label; every other control character is
not. The app repeats these limits in `MembershipScreening.validationFailure`, so a form the
core would reject never leaves the client.

## Not covered

- The form a joining member sees, and the `pending` membership state that gates it.
- `MEMBER_VERIFICATION` gateway events.
- Reading or writing the guild's `mfa_level` or `verification_level`, which are separate
  fields on the guild object.

## Verification

Offline only. The wire contract is asserted against a fake transport and the app against
the mock client. No call has been made against a live guild, and the sheet has not been
checked visually.
