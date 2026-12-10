# Reporting a member or a message

Both the member context menu ("Report…") and the profile card offer a report for
another user, and the message context menu reports a message. Each opens the same
native sheet.

## The questionnaire (Reports V3)

The official client's flow is a server-provided questionnaire. Sources: Discord
Userdoccers' Reports topic, which documents the menu object, node, element and
submission shapes.

- `GET /reporting/menu/{type}` (`user` or `message`) returns the menu: `version`,
  `variant`, `root_node_id`, `success_node_id`, `fail_node_id`, and a `nodes` map.
  Each node has `header`, optional `subheader`/`info`, `children` (`[name,
  target_node_id]` pairs), `elements`, and a `button` (`next`/`submit`/`done`/
  `cancel`, with an optional `target`). Element types handled: `checkbox` (rows of
  `[name, label, description?]`), `dropdown` (`title` + `value`/`label` options),
  `free_text` (`title`, `placeholder`, `rows`, `character_limit`, `pattern`), and
  `text`. Display-only elements (previews, breadcrumbs, block/mute upsells) are not
  submitted; a preview element shows the locally known text (display name or message
  content) when the caller has it.
- Walking appends each visited node id to `breadcrumbs`, root first. A node with
  `is_auto_submit` submits on arrival, as in the official client.
- `POST /reporting/{type}` submits `version`, `variant`, `name`, `language`,
  `breadcrumbs`, `elements` (only elements the menu marked `should_submit_data`:
  checkbox rows as arrays of arrays, dropdown/free-text as strings), `reported_user_id`
  for user reports, or `channel_id` + `message_id` (+ `guild_id`) for message
  reports. The answer's `report_id` ends the flow at the menu's success node.

A failed submission keeps the visitor on the node with their answers intact, so they
can retry.

## Fallback (Reports V1)

If the menu cannot be loaded, the sheet falls back to the older documented API:
`GET /report?user_id=…` (or `?channel_id=…&message_id=…`) lists reasons
(`reason`, `label`, `description`), and `POST /report` with `{user_id, reason}` or
`{channel_id, message_id, reason}` creates the report. If that also fails, the sheet
says so and offers a retry instead of pretending anything was sent.

## Limits

- Action elements Discord attaches to success nodes (block/mute the reported user,
  delete the message, leave the guild) are not performed by this sheet; the report
  itself is submitted either way. They remain available from the usual menus.
- The element encoding for checkbox/dropdown/free-text values follows the documented
  per-type shapes; it is not verified against a live account, because creating a real
  report to test it would file a false Trust & Safety report. Both APIs are covered
  against fake transports (Rust) and the mock client (Swift).
- DSA (unauthenticated, email-verified) reporting is not implemented; the signed-in
  questionnaire covers the same menu types the menus here offer.
