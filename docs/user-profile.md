# User profiles

Activate a message author's avatar or a member's avatar to open a native profile popover. It uses the user and, in the member list, member information already available to the client. Known presence, activities, nickname and roles appear when supplied. Copy User ID copies the displayed user's ID when the button is activated. The popover does not fetch a full profile; message rows may have less member information than the member list.

## Activities

A presence activity is projected twice: `AccountUser.activities` carries the one-line summary and `AccountUser.activity_views` the same activity with its images, timer, party and buttons, so both lists stay index-aligned. `activity_text` names every type Discord defines — `Playing`, `Streaming`, `Listening to`, `Watching` and `Competing in` — and keeps the bare name for a type it does not know. A custom status (type 4) is its state, not its name, and never reaches the rich list. An activity with no name, or an empty one, produces no summary rather than a bare verb.

`RichActivityType` mirrors that mapping in the app, so the summary line and the rich block cannot disagree. The profile card draws the type's symbol beside the activity name — tinted purple for a stream, secondary otherwise — and overlays the small image on the art's bottom-trailing corner with a background-coloured ring, the way Discord draws a platform badge. Both images go through the same URL guard as every other activity asset, so an unresolvable value is dropped rather than drawn as a broken tile.

Not covered: nothing here was verified against a live account, and the card was never seen on screen because screen capture is unavailable in this environment. The small image is only drawn when the core resolved a URL; a `small_text` without one is kept as a tooltip but has no tile to sit on.
