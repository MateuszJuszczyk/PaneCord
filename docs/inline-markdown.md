# Inline markdown

Message bodies are rendered by `MessageContentRenderer` in
`app/Sources/PaneCordKit/Features/Chat/MessageContent.swift`. Block structure (headings,
quotes, lists, code fences) is parsed by the renderer itself; inline markdown is handed to
`AttributedString(markdown:)`, which is CommonMark. Discord's inline syntax is not CommonMark,
and five rules differ in ways that change what a message looks like.

## The five differences

| Input | Discord | CommonMark (before) |
|---|---|---|
| `~~text~~` | strikethrough | delimiters dropped, no decoration |
| `__text__` | underline | bold |
| `___text___` | bold + underline | bold + italic |
| `~text~` | literal `~text~` | strikethrough |
| `un*frigging*believable` | literal asterisks | italic |

The first four are fixed in `DiscordInlineMarkdown` plus a branch in the renderer's scan loop;
the fifth is fixed by escaping the delimiter runs before the parse.

## How it works

`DiscordInlineMarkdown.escapeLiteralDelimiters(_:)` runs on the raw body before the scan. It
backslash-escapes:

- a `*` or `_` run with a word character on both sides, because Discord does not emphasise
  inside a word;
- a single `~`, because Discord has no single-tilde form.

The renderer's existing escape path then turns each `\x` into a literal `x`, so CommonMark
never sees the delimiter. An already-escaped delimiter is left alone, and a backslash that is
not itself an escape is copied through.

`~~`, `__` and `___` are intercepted in the scan loop, before the CommonMark parse, and
replaced with a sentinel whose substitution is the span's body parsed recursively and then
decorated. `~~` sets `strikethroughStyle`; `__` sets `underlineStyle`; `___` sets both
`underlineStyle` and `inlinePresentationIntent = .stronglyEmphasized`. Recursing means
emphasis, links and code inside the span still apply. Nesting is capped at four levels.

`DiscordInlineMarkdown.opensDecoration(_:count:)` decides which run lengths open a span: `~`
only at two, `_` at two or three. `DiscordInlineMarkdown.decorationClose(_:delimiter:count:)`
finds the closing run, which must be exactly as long as the opening one, so `~~~` does not
close a `~~` span and `__` does not close a `___` span. An escaped delimiter is skipped, so
`\~~` cannot close one.

## Known limits

- **An inline emoji inside a `~~`, `__` or `___` span is flattened to `:name:`.** The span's
  parts are joined into one run, so the emoji cannot stay an image. It is re-inserted as text
  rather than dropped.
- **`***text***` is bold+italic in both**, so that one matches.
- **A run of four or more underscores opens nothing.** Discord has no such form, so it is left
  to CommonMark.
- **The rules apply to the accessibility announcement too**, because `MessageAnnouncement` reads
  the same `rich` output.
- **Nothing was verified on screen.** Screen capture is unavailable in this environment, so the
  underline and strikethrough are asserted through the attributed runs, not seen rendered.
