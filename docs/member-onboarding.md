# Member-side onboarding

The member's half of guild onboarding: answering the prompts a community server asks when
someone joins. The moderator's half — writing the prompts — is the **Onboarding…** entry in
the guild menu, which reads and replaces the same form.

Nothing here was verified against a live Discord account. The route shapes come from the
unofficial user-client documentation, and every test runs against a fake transport or the
mock client. Treat the wire contract as a hypothesis until a real session confirms it.

## Routes

| Route | Use |
|---|---|
| `GET /guilds/{guild}/onboarding` | The form: prompts, options, and the options this member already picked |
| `POST /guilds/{guild}/onboarding-responses` | The answers |

Both are user-session routes. Discord's public bot documentation does not describe them, so
they are isolated in `pc-http` and versioned by this document rather than assumed stable.

## Request body

```json
{
  "onboarding_responses": ["10"],
  "onboarding_prompts_seen": { "9": 1763500000000 },
  "onboarding_responses_seen": { "10": 1763500000000, "11": 1763500000000 }
}
```

- `onboarding_responses` is the flat list of chosen option ids, as strings.
- `onboarding_prompts_seen` and `onboarding_responses_seen` stamp every prompt and every
  option the member was **shown**, not only the ones they picked. Discord uses these to stop
  re-showing the form, so a partial map leaves the form reappearing.
- The timestamps are milliseconds since the Unix epoch, taken once per submission so every
  entry in one body carries the same value.

## Validation

The core reads the form before it posts, so an answer the form does not offer is refused
before anything reaches the transport. `submit_guild_onboarding` rejects:

| Condition | Error |
|---|---|
| Zero guild id | `InvalidId` |
| Zero prompt id or zero option id | `InvalidId` |
| A prompt id the form does not carry | `InvalidId` |
| A prompt the form marks `in_onboarding: false` | `InvalidId` |
| An option id the prompt does not carry | `InvalidId` |
| The same prompt answered twice | `InvalidChannelSettings` |
| The same option chosen twice | `InvalidChannelSettings` |
| More than one option on a `single_select` prompt | `InvalidChannelSettings` |
| A `required` prompt left unanswered | `InvalidChannelSettings` |
| A guild with no onboarding (404) | `InvalidChannelSettings` |
| A guild whose onboarding is switched off | `InvalidChannelSettings` |

An answer carrying no options is dropped rather than rejected, so a skipped optional prompt
needs no special case at the call site.

## Layers

```rust
// pc-http
pub struct OnboardingAnswer { pub prompt_id: u64, pub option_ids: Vec<u64> }
pub async fn submit_guild_onboarding(&self, guild: u64, answers: Vec<OnboardingAnswer>) -> Result<(), Error>

// pc-ffi
pub struct OnboardingAnswerView { pub prompt_id: u64, pub option_ids: Vec<u64> }
pub async fn submit_guild_onboarding(&self, guild: u64, answers: Vec<OnboardingAnswerView>) -> Result<(), CoreError>
```

`GuildOnboarding` gained `responses: Vec<Snowflake>` — the option ids this member already
picked. Without it a reopened sheet cannot show the earlier answers and would silently
overwrite them.

```swift
// DiscordClientService
func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws

// AppModel
public func submitOnboarding(_ answers: OnboardingAnswers, guild: Snowflake) async -> Bool
public private(set) var onboardingSubmitError: String?
public private(set) var isSubmittingOnboarding: Bool
```

`OnboardingAnswers.build(form:selections:)` turns the sheet's `[promptID: Set<optionID>]`
into the answer list, dropping prompts with nothing selected and prompts outside onboarding.
`validationFailure(for:)` reports the first problem the core would refuse, and
`unansweredRequired(in:)` names the prompts still owed an answer so the sheet can say what is
missing instead of failing at the service.

## UI

`MemberOnboardingSheet` is opened from the guild menu as **Answer Onboarding…**. It lists
each prompt with its options as toggle rows — a filled circle for a single-select prompt, a
checkbox for a multi-select one — marks a required prompt with a red asterisk, and shows the
missing prompts above the Continue button. On success it dismisses and the local member is
marked with `STARTED_ONBOARDING` and `COMPLETED_ONBOARDING`, so the prompt does not reappear
before the next account refresh.

The sheet is never visually verified: screen capture is unavailable in this environment, so
its layout, the 320-point scroll area and the toggle rows are unconfirmed by eye.

## Channel browser

Below the prompts the sheet shows the channels the current picks unlock, in a collapsed
`DisclosureGroup` labelled with the count. `OnboardingChannelBrowser` computes it:

```swift
public struct OnboardingChannelBrowser: Equatable, Sendable {
    public struct Section: Identifiable, Equatable, Sendable {
        public var id: Snowflake?      // the category, or nil for uncategorised channels
        public var title: String
        public var channels: [Channel]
    }
    public var sections: [Section]
    public var unlockedChannelIDs: Set<Snowflake>
    public var isEmpty: Bool
    public var channelCount: Int

    public static func unlockedChannelIDs(form: GuildOnboarding,
                                          selections: [Snowflake: Set<Snowflake>]) -> Set<Snowflake>
    public static func build(form: GuildOnboarding,
                             selections: [Snowflake: Set<Snowflake>],
                             channels: [Channel]) -> OnboardingChannelBrowser
}
```

The unlocked set is the guild's `defaultChannelIDs` plus the `channelIDs` of every option the
member picked, counted only for prompts that are `inOnboarding` and carry an id. It is
recomputed on every render, so ticking an option adds its channels before the member submits.

Grouping mirrors the sidebar: uncategorised channels first, then each category in position
order, with the rows inside a section ordered by position. A category is never a row of its
own, a thread is never a row, and a category whose channels are all locked is dropped rather
than shown empty.

`unlockedChannelIDs` keeps ids the guild's channel list does not resolve — a channel deleted
since the form was written is still unlocked — while `channelCount` counts only the rows that
actually render, so a stale id is never promised to the member.

## Limits

- **No live verification.** No real `POST` was issued. The wire contract is asserted against
  a fake transport only.
- **The form is read on every submission.** That is one extra request per answer, spent to
  make the validation real and the seen maps complete. A caller that already holds a fresh
  form still pays for it.
- **`responses` is read but never written back.** The moderator save path does not send it,
  which is correct — Discord owns that field.
- **No member-verification gate.** Rules screening is a separate route and a separate sheet;
  see [membership screening](membership-screening.md). A guild that requires both shows two
  prompts in sequence, and nothing here orders them.
