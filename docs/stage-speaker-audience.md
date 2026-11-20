# Stage speaker and audience split

Updated 2026-11-19. A stage channel has two rows: the speakers, who can be heard, and
the audience, who cannot. Discord models the split with one flag on the voice state,
`suppress`, and one route changes it. Implemented and covered by offline tests; no
route here was exercised against a live account.

## Transport (`pc-http`)

| Action | Route | Body |
|---|---|---|
| Move a member between rows | `PATCH /guilds/{guild}/voice-states/{user}` | `{"suppress": bool}` |

`set_voice_suppressed(guild, user, suppressed)` sends that body. `suppressed: true`
puts the member in the audience, `false` makes them a speaker. Both ids are
validated before the transport, so a zero guild or user is `Error::InvalidId` and
nothing is sent.

The route names only the guild and the member, not the channel: Discord finds the
member's current voice state itself. That is why the app has to look the channel up
from the roster before it can show a per-channel control.

`@me` is deliberately not accepted. Discord requires `MUTE_MEMBERS` to move someone
else and refuses the request for yourself, so a self-move is not a supported
operation and offering one would only produce a 403.

## Why clearing the request is not enough

`request_to_speak_for(guild, channel, user, None)` clears a member's request
timestamp. That is what the app used to call "Invite to Speak", and it is
incomplete: clearing the request does not change `suppress`, so the member stays in
the audience and is still not heard. Granting the microphone needs both writes.

`AppModel.inviteToSpeak` now sends both, in that order. `AppModel.moveToAudience`
sends only the suppression, which is the reverse move.

## Bridge (`pc-ffi`)

```rust
pub async fn set_voice_suppressed(&self, guild: u64, user: u64, suppressed: bool) -> Result<(), CoreError>
```

It follows the existing spawn-and-map pattern, so a rejected id becomes
`CoreError::InvalidState` and never reaches the transport.

## App

`DiscordClientService.setVoiceSuppressed(guild:user:suppressed:)` is the protocol
entry, with a throwing default. `CoreDiscordClient` forwards it and refuses a zero
guild or user before the bridge. `MockDiscordClient` keeps a
`suppressedOverrides` map layered over the seeded roster, so a move stays observable
through `voiceParticipants`, and finds the channel from the roster because the route
names none.

`StagePanel` lists the speakers with a **Move to Audience** button, shown only to a
member holding `MUTE_MEMBERS`. The requester list keeps its **Invite to Speak**
button, which now performs both writes.

## Known gaps

- **The UI was not visually verified.** Screen capture is unavailable in this
  environment, so the speaker list, its spacing and the button placement are
  unverified beyond compiling.
- **Nothing was verified against a live account.** The route shape, the body and the
  error mapping are exercised only against a fake transport and the mock client.
- **`StagePanel` still uses English literals.** The whole panel does, so the two new
  strings match it rather than leaving one panel half-translated. Localizing the
  panel is a separate change.
- **No permission check on the route itself.** `canInviteToSpeak` reads
  `MUTE_MEMBERS` from the member's roles and ignores channel overwrites, so a member
  granted the permission only by an overwrite sees no control.
- **No move between channels.** The same route accepts `channel_id` to drag a member
  into another voice channel; that is not implemented.
