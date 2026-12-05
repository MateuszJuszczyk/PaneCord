# Age-restricted channels

Discord marks a channel age-restricted with `nsfw: true` on the channel object and
stores the account's willingness to see such content in `viewNsfwGuilds`. PaneCord
read `isNSFW` only in the channel-edit sheet, so an age-restricted channel opened
straight into its timeline no matter what the account said.

**Status: implemented, offline-tested, not verified against a live account.**
The field names are the ones the official client sends. The interstitial was never
seen on screen — screen capture is unavailable in this environment.

## Behaviour

| `viewNsfwGuilds` | Channel `nsfw` | Result |
|---|---|---|
| `true` | `true` | timeline |
| `false` or unreported | `true` | interstitial, then timeline for the rest of the session |
| either | `false` | timeline |

An unreported flag asks. That is the safe default: a settings payload that omits
the field must not silently unlock age-restricted content.
The same interstitial covers forums. The app also waits for acknowledgement
before reading any text-to-speech message from the selected channel.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `pc-model`, `pc-ffi` | `Channel`, `AccountChannel` | preserve the age flag in REST listings and channel responses |
| `PaneCordKit` | `AgeRestriction` | `allowsNSFW` from the account, `acknowledged` per session, `needsConfirmation(_:)` |
| `AppModel` | `acknowledgedNSFWChannels: Set<Snowflake>` | session state, never written back |
| `AppModel` | `needsAgeConfirmation(_:)`, `acknowledgeAgeRestriction(_:)` | the two calls the chat makes |
| `ChatView` | `AgeRestrictedChannelView` | replaces the timeline or forum, keeps the channel selected |

`AgeRestriction.acknowledging(_:)` returns the same value when the channel was
already acknowledged, so a repeated tap does not churn the view.

## Why the acknowledgement is not persisted

Discord's own client remembers the answer for the session and leaves the permanent
choice to the account flag. Writing a local acknowledgement would make PaneCord
disagree with the web client about what the account allows, and there would be no
way to tell which one the reader meant. The interstitial's body text points at
**Settings → Privacy** for the permanent switch.

## Not covered

- **Guild-level restriction.** Discord also marks a whole guild age-restricted. The
  projected `Guild` carries no `nsfw` field, so a guild gate would need a core
  change first; only channels are gated today.
- **`viewNsfwCommands`** is stored and still unapplied. PaneCord does not register
  application commands, so there is nothing to gate.
- Nothing was verified against a live account; the flag names come from the official
  client, not from a captured session.
- The UI was never visually verified. The build and tests prove the gate is reached;
  they do not prove the interstitial looks right.
