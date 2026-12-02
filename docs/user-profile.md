# User profiles

Activate an avatar in chat, the member list, or the friends list to open a native profile popover. It shows what the client already knows and requests the profile on demand, with the current server as context when applicable. Known presence, activities, nickname and roles appear when supplied. Copy User ID copies the displayed user's ID.

## Mutuals

The profile request asks for shared servers, mutual friends, and the mutual friend count. The popover shows the friend records Discord returns with their avatars and display names or usernames. An entry without either name shows its user ID. When Discord provides only a count, the popover shows the count by itself. When Discord provides identities without a count, the popover lists the identities.

Shared servers use their names from the account's server list when available. Any server whose name is unavailable appears by ID. Both lists scroll when they reach the popover's height limits, so every returned entry is accessible.

## Activities

A presence activity is projected twice: `AccountUser.activities` carries the one-line summary and `AccountUser.activity_views` the same activity with its images, timer, party and buttons, so both lists stay index-aligned. `activity_text` names every type Discord defines — `Playing`, `Streaming`, `Listening to`, `Watching` and `Competing in` — and keeps the bare name for a type it does not know. A custom status (type 4) is its state, not its name, and never reaches the rich list. An activity with no name, or an empty one, produces no summary rather than a bare verb.

`RichActivityType` mirrors that mapping in the app, so the summary line and the rich block cannot disagree. The profile card draws the type's symbol beside the activity name — tinted purple for a stream, secondary otherwise — and overlays the small image on the art's bottom-trailing corner with a background-coloured ring, the way Discord draws a platform badge. Both images go through the same URL guard as every other activity asset, so an unresolvable value is dropped rather than drawn as a broken tile.

Not covered: nothing here was verified against a live account, and the card was never seen on screen because screen capture is unavailable in this environment. The small image is only drawn when the core resolved a URL; a `small_text` without one is kept as a tooltip but has no tile to sit on.

## Chat mentions and card appearance

Selecting a user mention or a named participant in a system message opens their profile from the conversation. A spoiler reveals its mentions before they can be activated. The card loads its badge catalog separately, so a slow catalog cannot delay the profile. It shows up to six visible, earned badges in catalog order.

In a server, the card prefers the member’s avatar, banner, bio and pronouns when Discord supplies them. The account banner and bio provide fallbacks. Tall cards scroll. My Account reads the owned badge catalog on opening and writes display settings only after an edit. Hidden badges remain in the editor so they can be shown again.

## Editing your profile

Open **Settings → My Account → Edit Profile** to edit your global bio and pronouns. The editor also offers a banner color when the account profile includes that field. Changes appear in a local preview. Save sends the changed fields and reads back the profile to confirm them. Clearing a text field removes its value, and restoring the default color clears the saved color. If saving fails, the editor keeps the draft open.
