# Inline markdown

Message bodies are rendered by `MessageContentRenderer` in
`app/Sources/PaneCordKit/Features/Chat/MessageContent.swift`. Block structure (headings,
quotes, lists, code fences) is parsed by the renderer itself; inline markdown is handed to
`AttributedString(markdown:)`, which is CommonMark. Discord's inline syntax is not CommonMark,
and four rules differ in ways that change what a message looks like.

## The four differences

| Input | Discord | CommonMark (before) |
|---|---|---|
| `~~text~~` | strikethrough | delimiters dropped, no decoration |
| `__text__` | underline | bold |
| `~text~` | literal `~text~` | strikethrough |
| `un*frigging*believable` | literal asterisks | italic |

The first three are fixed in `DiscordInlineMarkdown` plus a branch in the renderer's scan loop;
the fourth is fixed by escaping the delimiter runs before the parse.

## How it works

`DiscordInlineMarkdown.escapeLiteralDelimiters(_:)` runs on the raw body before the scan. It
backslash-escapes:

- a `*` or `_` run with a word character on both sides, because Discord does not emphasise
  inside a word;
- a single `~`, because Discord has no single-tilde form.

The renderer's existing escape path then turns each `\x` into a literal `x`, so CommonMark
never sees the delimiter. An already-escaped delimiter is left alone, and a backslash that is
not itself an escape is copied through.

`~~` and `__` are intercepted in the scan loop, before the CommonMark parse, and replaced with
a sentinel whose substitution is the span's body parsed recursively and then decorated with
`strikethroughStyle` or `underlineStyle`. Recursing means emphasis, links and code inside the
span still apply. Nesting is capped at four levels.

`DiscordInlineMarkdown.decorationClose(_:delimiter:)` finds the closing run: it must be exactly
two characters, so `~~~` does not close a `~~` span, and an escaped delimiter is skipped, so
`\~~` cannot close one.

## Known limits

- **An inline emoji inside a `~~` or `__` span is flattened to `:name:`.** The span's parts are
  joined into one run, so the emoji cannot stay an image. It is re-inserted as text rather than
  dropped.
- **`___text___` is not bold+underline.** A run of three underscores is left to CommonMark,
  which renders bold+italic. Discord renders bold+underline.
- **`***text***` is bold+italic in both**, so that one matches.
- **The rules apply to the accessibility announcement too**, because `MessageAnnouncement` reads
  the same `rich` output.
- **Nothing was verified on screen.** Screen capture is unavailable in this environment, so the
  underline and strikethrough are asserted through the attributed runs, not seen rendered.
