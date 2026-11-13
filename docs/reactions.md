# Reactions

PaneCord uses Discord's [Create Reaction and Delete Own Reaction endpoints](https://docs.discord.com/developers/resources/message#create-reaction), which return 204 and emit gateway events. The emoji is one URL-encoded path segment: Unicode is encoded as UTF-8; custom emoji use `name:id` before encoding. Only the current user's normal reaction is changed.

The timeline does not invent counts: it waits for gateway or history data, deduplicates concurrent requests per message and emoji, and exposes failures through `lastError`. A failed request can be retried by selecting the chip again. The mock changes its stored history.

The selected timeline is wired through observable row actions. Existing chips show pending state and are disabled for duplicate in-flight changes; common Unicode choices are available in the message context menu. A floating chat status also covers reactions without an existing chip. Late gateway updates/deletes win over history refreshes; cancellation skips a follow-up history request. The mock updates stored history and is covered by the same add/remove flow. Seven deterministic Swift lifecycle tests cover these behaviors; HTTP encoding/authentication/204 handling has injected-transport coverage. No live account or native UI was exercised.
