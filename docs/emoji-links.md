# Custom emoji image links

The composer's Emoji tools menu explicitly converts typed `<:name:id>` and `<a:name:id>` tokens into Discord CDN image links. Static tokens use PNG and animated tokens use GIF. The transformed draft is visible before the user sends it; conversion does not send anything, change permissions or grant Nitro entitlements. Native Unicode emoji remain available through macOS text input; this is not a custom emoji picker.

The action preserves escaped tokens and rejects zero/overflowing IDs. It is unavailable for drafts containing code backticks, spoiler delimiters or Markdown link destinations, until a complete shared Markdown parser can preserve mixed syntax safely. It also rejects conversion that would exceed 2,000 UTF-16 code units rather than truncating text. The action applies to the active compose/edit buffer through the existing selection-reset binding and is disabled while an edit is saving. Reply state is preserved. The receiver sees ordinary links, subject to Discord's preview behavior.

Offline tests cover static/animated tokens, Unicode, escaped/invalid tokens, protected syntax, output length and idempotence. Native menu/focus behavior and real-account image previews remain unverified. No account call is needed to perform conversion.
