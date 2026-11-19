# Membership screening

Guild membership screening is the form a new member fills in before they can talk.
PaneCord reads and replaces it as a moderator, and submits it as a member.

## Routes

| Call | Route |
|---|---|
| `membership_screening(guild)` | `GET /guilds/{guild}/member-verification` |
| `modify_membership_screening(guild, description, fields)` | `PATCH /guilds/{guild}/member-verification` |
| `submit_membership_screening(guild, submission)` | `PUT /guilds/{guild}/requests/@me` |

Discord has no partial update for the form route, so a save replaces the whole form. A field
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

## Submitting the form as a member

```rust
pub struct ScreeningAnswer { pub label: String, pub value: String }

pub struct ScreeningSubmission {
    pub version: u64,                  // the version the member was shown
    pub answers: Vec<ScreeningAnswer>,
}
```

The body is `{"form_fields": {"<label>": "<value>", ...}, "version": N}`: Discord keys the
answers by the field's label, not by an id, so the label is the identity on both sides.

| Rule | Failure |
|---|---|
| guild id is zero | `InvalidInput` |
| version is zero | `InvalidInput` |
| no answers, or more than 5 | `InvalidInput` |
| label blank, over 45 characters, or containing a control character | `InvalidInput` |
| two answers with the same trimmed label | `InvalidInput` |
| answer over 1000 characters | `InvalidInput` |

A control character in an *answer* is not rejected, because the core does not reject it
either; only labels are checked. The route answers `204` with no body.

### Member flags

`GuildMember.flags` is now read, and `MemberView`/`Member` carry it. Bit 1
(`COMPLETED_ONBOARDING`) is set once the form is accepted and bit 2
(`BYPASSES_VERIFICATION`) for a member the guild exempts; either means the member owes
nothing. `Member.hasCompletedScreening` is that test.

### The prompt

`AppModel.checkScreeningPrompt(guild:)` runs after a guild is selected. It clears the prompt
when the member is already flagged, and otherwise reads the form: a form with no fields, or a
failed read, leaves the prompt closed rather than blocking the member. A form with fields
opens the **Before you join** sheet.

`ScreeningSubmission.build(screening:terms:texts:)` turns the sheet's state into answers: a
ticked terms row answers `"true"`, a text row contributes its trimmed value and is left out
when empty. `missingRequired(in:)` names the required fields still unanswered, so the sheet
can say what is missing instead of failing at the service. On success the prompt clears and
`MemberFlags.completedOnboarding` is set on the local member record, since the route returns
no body.

## Not covered

- The `pending` membership state that gates the form, and the gateway events that announce
  it (`GUILD_MEMBER_UPDATE` flags are read, but no event drives the prompt).
- Reading or writing the guild's `mfa_level` or `verification_level`, which are separate
  fields on the guild object.
- Onboarding channel selection, which is a different route (`/guilds/{guild}/onboarding`).

## Verification

Offline only. The wire contract is asserted against a fake transport and the app against
the mock client. No call has been made against a live guild, and neither sheet has been
checked visually.
