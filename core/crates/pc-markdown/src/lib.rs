//! Discord-flavoured markdown parser.
//!
//! [`parse`] turns message content into a [`Document`] made of [`Block`]s,
//! each holding [`Inline`] nodes. The parser never panics, is deterministic,
//! and bounds both the input size ([`MAX_INPUT_BYTES`]) and the nesting depth
//! ([`MAX_INLINE_DEPTH`], [`MAX_BLOCK_DEPTH`]). Anything that does not form a
//! valid construct falls back to literal text.
//!
//! Inline precedence at any position is: backslash escape, code span, Discord
//! token (`<...>`), masked link, bare URL, then emphasis delimiters in the
//! order `||`, `~~`, `**`, `__`, `*`, `_`. A delimiter is closed by the first
//! valid closer after it.

/// Inputs longer than this are truncated (at a char boundary) before parsing.
pub const MAX_INPUT_BYTES: usize = 32 * 1024;
/// Maximum inline nesting; deeper delimiters are kept as literal text.
pub const MAX_INLINE_DEPTH: usize = 16;
/// Maximum blockquote nesting; deeper quote markers are kept as literal text.
pub const MAX_BLOCK_DEPTH: usize = 4;

const MAX_TOKEN_BYTES: usize = 128;

/// A parsed message.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Document {
    pub blocks: Vec<Block>,
    /// True when the input exceeded [`MAX_INPUT_BYTES`] and was cut short.
    pub truncated: bool,
}

impl Document {
    /// Plain-text rendering (markup stripped), e.g. for notifications.
    #[must_use]
    pub fn plain_text(&self) -> String {
        let mut out = String::new();
        for (i, block) in self.blocks.iter().enumerate() {
            if i > 0 {
                out.push('\n');
            }
            block.write_plain(&mut out);
        }
        out
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ListKind {
    Unordered,
    /// Ordered list; carries the number of the first item.
    Ordered(u64),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Block {
    Paragraph(Vec<Inline>),
    Heading {
        level: u8,
        content: Vec<Inline>,
    },
    BlockQuote(Vec<Block>),
    List {
        kind: ListKind,
        items: Vec<Vec<Inline>>,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
    },
    Rule,
}

impl Block {
    fn write_plain(&self, out: &mut String) {
        match self {
            Block::Paragraph(c) | Block::Heading { content: c, .. } => write_inlines(c, out),
            Block::BlockQuote(blocks) => {
                for (i, b) in blocks.iter().enumerate() {
                    if i > 0 {
                        out.push('\n');
                    }
                    b.write_plain(out);
                }
            }
            Block::List { items, .. } => {
                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        out.push('\n');
                    }
                    write_inlines(item, out);
                }
            }
            Block::CodeBlock { code, .. } => out.push_str(code),
            Block::Rule => {}
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Inline {
    Text(String),
    SoftBreak,
    HardBreak,
    Bold(Vec<Inline>),
    Italic(Vec<Inline>),
    Underline(Vec<Inline>),
    Strikethrough(Vec<Inline>),
    Spoiler(Vec<Inline>),
    Code(String),
    Link {
        label: Vec<Inline>,
        url: String,
    },
    Url(String),
    UserMention(u64),
    RoleMention(u64),
    ChannelMention(u64),
    Emoji {
        name: String,
        id: u64,
        animated: bool,
    },
    Timestamp {
        unix: i64,
        style: Option<char>,
    },
}

fn write_inlines(nodes: &[Inline], out: &mut String) {
    for n in nodes {
        match n {
            Inline::Text(t) | Inline::Code(t) | Inline::Url(t) => out.push_str(t),
            Inline::SoftBreak | Inline::HardBreak => out.push('\n'),
            Inline::Bold(c)
            | Inline::Italic(c)
            | Inline::Underline(c)
            | Inline::Strikethrough(c)
            | Inline::Link { label: c, .. } => write_inlines(c, out),
            Inline::Spoiler(_) => out.push_str("[spoiler]"),
            Inline::UserMention(_) => out.push_str("@user"),
            Inline::RoleMention(_) => out.push_str("@role"),
            Inline::ChannelMention(_) => out.push_str("#channel"),
            Inline::Emoji { name, .. } => {
                out.push(':');
                out.push_str(name);
                out.push(':');
            }
            Inline::Timestamp { unix, .. } => out.push_str(&unix.to_string()),
        }
    }
}

/// Parse Discord message markdown.
#[must_use]
pub fn parse(input: &str) -> Document {
    let mut end = input.len().min(MAX_INPUT_BYTES);
    while !input.is_char_boundary(end) {
        end -= 1;
    }
    let text = &input[..end];
    let lines: Vec<&str> = text
        .split('\n')
        .map(|l| l.strip_suffix('\r').unwrap_or(l))
        .collect();
    Document {
        blocks: parse_blocks(&lines, 0),
        truncated: end < input.len(),
    }
}

// ---------------------------------------------------------------- blocks

fn parse_blocks(lines: &[&str], depth: usize) -> Vec<Block> {
    let mut out = Vec::new();
    let mut i = 0;
    let mut no_closing_fence = false;
    while i < lines.len() {
        let line = lines[i];
        if line.trim().is_empty() {
            i += 1;
            continue;
        }
        if !no_closing_fence && let Some((block, next)) = try_fence(lines, i, &mut no_closing_fence)
        {
            out.push(block);
            i = next;
            continue;
        }
        if let Some((level, rest)) = heading(line) {
            out.push(Block::Heading {
                level,
                content: parse_inlines(rest, 0),
            });
            i += 1;
            continue;
        }
        if is_rule(line) {
            out.push(Block::Rule);
            i += 1;
            continue;
        }
        if depth < MAX_BLOCK_DEPTH {
            if let Some(rest) = multi_quote(line) {
                let mut inner = vec![rest];
                inner.extend_from_slice(&lines[i + 1..]);
                out.push(Block::BlockQuote(parse_blocks(&inner, depth + 1)));
                break;
            }
            if quote_line(line).is_some() {
                let mut inner = Vec::new();
                while let Some(rest) = lines.get(i).and_then(|l| quote_line(l)) {
                    inner.push(rest);
                    i += 1;
                }
                out.push(Block::BlockQuote(parse_blocks(&inner, depth + 1)));
                continue;
            }
        }
        if let Some((kind, _)) = list_marker(line) {
            let ordered = matches!(kind, ListKind::Ordered(_));
            let mut items = Vec::new();
            while let Some((k, rest)) = lines.get(i).and_then(|l| list_marker(l)) {
                if matches!(k, ListKind::Ordered(_)) != ordered {
                    break;
                }
                items.push(parse_inlines(rest, 0));
                i += 1;
            }
            out.push(Block::List { kind, items });
            continue;
        }
        let start = i;
        i += 1;
        while i < lines.len()
            && !lines[i].trim().is_empty()
            && !starts_block(lines, i, depth, &mut no_closing_fence)
        {
            i += 1;
        }
        let text = lines[start..i].join("\n");
        out.push(Block::Paragraph(parse_inlines(&text, 0)));
    }
    out
}

fn starts_block(lines: &[&str], i: usize, depth: usize, no_closing_fence: &mut bool) -> bool {
    let l = lines[i];
    heading(l).is_some()
        || is_rule(l)
        || list_marker(l).is_some()
        || (depth < MAX_BLOCK_DEPTH && (quote_line(l).is_some() || multi_quote(l).is_some()))
        || (!*no_closing_fence && has_closing_fence(lines, i, no_closing_fence))
}

fn heading(line: &str) -> Option<(u8, &str)> {
    for (level, prefix) in [(3u8, "### "), (2, "## "), (1, "# ")] {
        if let Some(rest) = line.strip_prefix(prefix)
            && !rest.trim().is_empty()
        {
            return Some((level, rest.trim()));
        }
    }
    None
}

fn is_rule(line: &str) -> bool {
    let t = line.trim();
    t.len() >= 3 && ['-', '*', '_'].iter().any(|&c| t.chars().all(|x| x == c))
}

fn quote_line(line: &str) -> Option<&str> {
    if line == ">" {
        return Some("");
    }
    if multi_quote(line).is_some() {
        return None;
    }
    line.strip_prefix("> ")
}

fn multi_quote(line: &str) -> Option<&str> {
    if line == ">>>" {
        return Some("");
    }
    line.strip_prefix(">>> ")
}

fn list_marker(line: &str) -> Option<(ListKind, &str)> {
    for m in ["- ", "* ", "+ "] {
        if let Some(rest) = line.strip_prefix(m) {
            return Some((ListKind::Unordered, rest));
        }
    }
    let digits = line.bytes().take_while(u8::is_ascii_digit).count();
    if (1..=9).contains(&digits)
        && let Some(rest) = line[digits..].strip_prefix(". ")
    {
        let n = line[..digits].parse().ok()?;
        return Some((ListKind::Ordered(n), rest));
    }
    None
}

fn has_closing_fence(lines: &[&str], i: usize, no_closing_fence: &mut bool) -> bool {
    let Some(rest) = lines[i].trim_start().strip_prefix("```") else {
        return false;
    };
    if rest.contains("```") {
        return false;
    }
    if lines[i + 1..]
        .iter()
        .any(|line| line.trim_end().ends_with("```"))
    {
        return true;
    }
    *no_closing_fence = true;
    false
}

fn try_fence(lines: &[&str], i: usize, no_closing_fence: &mut bool) -> Option<(Block, usize)> {
    let rest = lines[i].trim_start().strip_prefix("```")?;
    if rest.contains("```") {
        return None; // single-line ```code``` is an inline code span
    }
    let r = rest.trim();
    let is_lang = !r.is_empty()
        && r.len() <= 32
        && r.chars()
            .all(|c| c.is_ascii_alphanumeric() || "+-_#.".contains(c));
    let mut code: Vec<&str> = Vec::new();
    let language = if is_lang {
        Some(r.to_ascii_lowercase())
    } else {
        if !r.is_empty() {
            code.push(rest);
        }
        None
    };
    for (j, line) in lines.iter().enumerate().skip(i + 1) {
        if let Some(before) = line.trim_end().strip_suffix("```") {
            if !before.trim().is_empty() {
                code.push(before);
            }
            return Some((
                Block::CodeBlock {
                    language,
                    code: code.join("\n"),
                },
                j + 1,
            ));
        }
        code.push(line);
    }
    *no_closing_fence = true;
    None
}

// ---------------------------------------------------------------- inlines

#[derive(Clone, Copy)]
enum Kind {
    Spoiler,
    Strike,
    Bold,
    Underline,
    Italic,
}

/// (delimiter byte, width, kind) in precedence order.
const DELIMS: [(u8, usize, Kind); 6] = [
    (b'|', 2, Kind::Spoiler),
    (b'~', 2, Kind::Strike),
    (b'*', 2, Kind::Bold),
    (b'_', 2, Kind::Underline),
    (b'*', 1, Kind::Italic),
    (b'_', 1, Kind::Italic),
];

fn parse_inlines(s: &str, depth: usize) -> Vec<Inline> {
    InlineParser {
        s,
        depth,
        out: Vec::new(),
        buf: String::new(),
        no_close: [false; 6],
        no_tick: Vec::new(),
        bracket: None,
    }
    .run()
}

struct InlineParser<'a> {
    s: &'a str,
    depth: usize,
    out: Vec<Inline>,
    buf: String,
    /// Memo: delimiter `k` has no closer after the current position.
    no_close: [bool; 6],
    /// Memo: backtick run lengths with no closer after the current position.
    no_tick: Vec<usize>,
    /// Memo: last `]` search result as (searched-from, found-at).
    bracket: Option<(usize, Option<usize>)>,
}

fn run_len(b: &[u8], i: usize, c: u8) -> usize {
    b[i..].iter().take_while(|&&x| x == c).count()
}

fn char_at(s: &str, i: usize) -> Option<char> {
    s.get(i..).and_then(|t| t.chars().next())
}

fn char_before(s: &str, i: usize) -> Option<char> {
    s[..i].chars().next_back()
}

impl InlineParser<'_> {
    fn flush(&mut self) {
        if !self.buf.is_empty() {
            self.out.push(Inline::Text(std::mem::take(&mut self.buf)));
        }
    }

    fn push(&mut self, node: Inline) {
        self.flush();
        self.out.push(node);
    }

    fn run(mut self) -> Vec<Inline> {
        let s = self.s;
        let b = s.as_bytes();
        let mut pos = 0;
        while pos < b.len() {
            if let Some(next) = self.step(pos) {
                pos = next;
                continue;
            }
            let c = char_at(s, pos).unwrap_or('\u{FFFD}');
            self.buf.push(c);
            pos += c.len_utf8().max(1);
        }
        self.flush();
        self.out
    }

    /// Try to consume a construct at `pos`; returns the new position.
    fn step(&mut self, pos: usize) -> Option<usize> {
        let s = self.s;
        let b = s.as_bytes();
        match b[pos] {
            b'\\' => {
                let n = char_at(s, pos + 1)?;
                if n == '\n' {
                    self.push(Inline::HardBreak);
                    return Some(pos + 2);
                }
                if n.is_ascii_punctuation() {
                    self.buf.push(n);
                    return Some(pos + 2);
                }
                None
            }
            b'\n' => {
                let trimmed = self.buf.trim_end_matches(' ').len();
                let hard = self.buf.len() - trimmed >= 2;
                self.buf.truncate(trimmed);
                self.push(if hard {
                    Inline::HardBreak
                } else {
                    Inline::SoftBreak
                });
                Some(pos + 1)
            }
            b'`' => {
                let n = run_len(b, pos, b'`');
                if !self.no_tick.contains(&n) {
                    if let Some(close) = tick_close(b, pos + n, n) {
                        let raw = &s[pos + n..close];
                        let code = if raw.len() >= 2
                            && raw.starts_with(' ')
                            && raw.ends_with(' ')
                            && !raw.trim().is_empty()
                        {
                            &raw[1..raw.len() - 1]
                        } else {
                            raw
                        };
                        self.push(Inline::Code(code.to_owned()));
                        return Some(close + n);
                    }
                    self.no_tick.push(n);
                }
                self.buf.push_str(&s[pos..pos + n]);
                Some(pos + n)
            }
            b'<' => {
                let (node, len) = token(&s[pos..])?;
                self.push(node);
                Some(pos + len)
            }
            b'[' if self.depth < MAX_INLINE_DEPTH => self.link(pos),
            b'h' => self.bare_url(pos),
            b'|' | b'~' | b'*' | b'_' if self.depth < MAX_INLINE_DEPTH => self.delim(pos),
            _ => None,
        }
    }

    fn delim(&mut self, pos: usize) -> Option<usize> {
        let s = self.s;
        let b = s.as_bytes();
        let c = b[pos];
        let run = run_len(b, pos, c);
        for (k, &(dc, n, kind)) in DELIMS.iter().enumerate() {
            if dc != c || run < n || self.no_close[k] {
                continue;
            }
            let after = char_at(s, pos + n);
            if n == 1 {
                // Single delimiters need non-space content and no adjacent delimiter.
                if after.is_none_or(|a| a.is_whitespace() || a == c as char) {
                    continue;
                }
                if c == b'_' && char_before(s, pos).is_some_and(char::is_alphanumeric) {
                    continue;
                }
            }
            match find_close(s, pos + n, c, n) {
                Some(close) => {
                    let inner = parse_inlines(&s[pos + n..close], self.depth + 1);
                    self.push(match kind {
                        Kind::Spoiler => Inline::Spoiler(inner),
                        Kind::Strike => Inline::Strikethrough(inner),
                        Kind::Bold => Inline::Bold(inner),
                        Kind::Underline => Inline::Underline(inner),
                        Kind::Italic => Inline::Italic(inner),
                    });
                    return Some(close + n);
                }
                None => self.no_close[k] = true,
            }
        }
        None
    }

    fn link(&mut self, pos: usize) -> Option<usize> {
        let s = self.s;
        let b = s.as_bytes();
        let close = match self.bracket {
            Some((from, found)) if from <= pos && found.is_none_or(|f| f > pos) => found,
            _ => {
                let found = find_byte(b, pos + 1, b']');
                self.bracket = Some((pos, found));
                found
            }
        }?;
        if close == pos + 1 || b.get(close + 1) != Some(&b'(') {
            return None;
        }
        let url_start = close + 2;
        let url_len = b[url_start..]
            .iter()
            .take_while(|&&x| x != b')' && !x.is_ascii_whitespace())
            .count();
        if b.get(url_start + url_len) != Some(&b')') {
            return None;
        }
        let url = &s[url_start..url_start + url_len];
        if !is_http(url) {
            return None;
        }
        let label = parse_inlines(&s[pos + 1..close], self.depth + 1);
        self.push(Inline::Link {
            label,
            url: url.to_owned(),
        });
        Some(url_start + url_len + 1)
    }

    fn bare_url(&mut self, pos: usize) -> Option<usize> {
        let s = self.s;
        if char_before(s, pos).is_some_and(char::is_alphanumeric) {
            return None;
        }
        let rest = &s[pos..];
        if !is_http(rest) {
            return None;
        }
        let mut end = rest
            .find(|c: char| c.is_whitespace() || c == '<')
            .unwrap_or(rest.len());
        let mut open_parens = 0usize;
        let mut close_parens = 0usize;
        for &byte in &rest.as_bytes()[..end] {
            if byte == b'(' {
                open_parens += 1;
            } else if byte == b')' {
                close_parens += 1;
            }
        }
        let bytes = rest.as_bytes();
        while end > 0 {
            let last = bytes[end - 1];
            if matches!(last, b'.' | b',' | b':' | b';' | b'!' | b'?' | b'"' | b'\'') {
                end -= 1;
            } else if last == b')' && close_parens > open_parens {
                close_parens -= 1;
                end -= 1;
            } else {
                break;
            }
        }
        let url = &rest[..end];
        if !is_http(url) {
            return None;
        }
        self.push(Inline::Url(url.to_owned()));
        Some(pos + end)
    }
}

/// True for `http://x...` / `https://x...` with a non-empty host.
fn is_http(s: &str) -> bool {
    let after = s
        .strip_prefix("https://")
        .or_else(|| s.strip_prefix("http://"));
    after.is_some_and(|a| {
        a.chars()
            .next()
            .is_some_and(|c| !c.is_whitespace() && c != '/')
    })
}

fn find_byte(b: &[u8], from: usize, target: u8) -> Option<usize> {
    let mut i = from;
    while i < b.len() {
        match b[i] {
            b'\\' => i += 2,
            x if x == target => return Some(i),
            _ => i += 1,
        }
    }
    None
}

fn tick_close(b: &[u8], from: usize, n: usize) -> Option<usize> {
    let mut i = from;
    while i < b.len() {
        if b[i] == b'`' {
            let len = run_len(b, i, b'`');
            if len == n {
                return Some(i);
            }
            i += len;
        } else {
            i += 1;
        }
    }
    None
}

/// Find the closer for a delimiter of byte `c` and width `n` opened just before `from`.
fn find_close(s: &str, from: usize, c: u8, n: usize) -> Option<usize> {
    let b = s.as_bytes();
    let mut i = from;
    while i < b.len() {
        if b[i] == b'\\' {
            i += 2;
            continue;
        }
        if b[i] != c {
            i += 1;
            continue;
        }
        let len = run_len(b, i, c);
        // A run of exactly 2 closes nothing for single delimiters (it is bold/underline).
        let fits = if n == 1 { len != 2 } else { len >= n };
        let close = i + len - n;
        if fits && close > from {
            let ok = if n == 1 {
                let before_ws = char_before(s, close).is_some_and(char::is_whitespace);
                let after_word =
                    c == b'_' && char_at(s, close + n).is_some_and(char::is_alphanumeric);
                !before_ws && !after_word
            } else {
                true
            };
            if ok {
                return Some(close);
            }
        }
        i += len;
    }
    None
}

/// Parse a `<...>` Discord token at the start of `s`; returns the node and byte length.
fn token(s: &str) -> Option<(Inline, usize)> {
    let end = s
        .bytes()
        .take(MAX_TOKEN_BYTES)
        .position(|x| x == b'>' || x.is_ascii_whitespace())?;
    if s.as_bytes()[end] != b'>' {
        return None;
    }
    let inner = &s[1..end];
    let len = end + 1;
    let snowflake = |t: &str| -> Option<u64> {
        if t.is_empty() || t.len() > 20 || !t.bytes().all(|x| x.is_ascii_digit()) {
            return None;
        }
        t.parse().ok()
    };
    let node = if let Some(id) = inner.strip_prefix("@!") {
        Inline::UserMention(snowflake(id)?)
    } else if let Some(id) = inner.strip_prefix("@&") {
        Inline::RoleMention(snowflake(id)?)
    } else if let Some(id) = inner.strip_prefix('@') {
        Inline::UserMention(snowflake(id)?)
    } else if let Some(id) = inner.strip_prefix('#') {
        Inline::ChannelMention(snowflake(id)?)
    } else if let Some(rest) = inner.strip_prefix("t:") {
        let (unix, style) = match rest.split_once(':') {
            Some((u, st)) => {
                let mut cs = st.chars();
                let ch = cs.next()?;
                if cs.next().is_some() || !"tTdDfFR".contains(ch) {
                    return None;
                }
                (u, Some(ch))
            }
            None => (rest, None),
        };
        let digits = unix.strip_prefix('-').unwrap_or(unix);
        if digits.is_empty() || digits.len() > 18 || !digits.bytes().all(|x| x.is_ascii_digit()) {
            return None;
        }
        Inline::Timestamp {
            unix: unix.parse().ok()?,
            style,
        }
    } else if inner.starts_with(':') || inner.starts_with("a:") {
        let animated = inner.starts_with('a');
        let body = &inner[if animated { 2 } else { 1 }..];
        let (name, id) = body.split_once(':')?;
        let valid_name = (2..=32).contains(&name.len())
            && name.bytes().all(|x| x.is_ascii_alphanumeric() || x == b'_');
        if !valid_name {
            return None;
        }
        Inline::Emoji {
            name: name.to_owned(),
            id: snowflake(id)?,
            animated,
        }
    } else if is_http(inner) {
        Inline::Url(inner.to_owned())
    } else {
        return None;
    };
    Some((node, len))
}

// ---------------------------------------------------------------- tests

#[cfg(test)]
mod tests {
    use super::*;
    use Inline::*;

    fn t(s: &str) -> Inline {
        Text(s.to_owned())
    }

    fn inl(s: &str) -> Vec<Inline> {
        match parse(s).blocks.as_slice() {
            [Block::Paragraph(c)] => c.clone(),
            other => panic!("expected one paragraph, got {other:?}"),
        }
    }

    #[test]
    fn empty_and_whitespace() {
        assert_eq!(parse("").blocks, vec![]);
        assert_eq!(parse("  \n\n ").blocks, vec![]);
    }

    #[test]
    fn paragraphs_and_breaks() {
        let d = parse("a\nb\n\nc");
        assert_eq!(
            d.blocks,
            vec![
                Block::Paragraph(vec![t("a"), SoftBreak, t("b")]),
                Block::Paragraph(vec![t("c")]),
            ]
        );
        assert_eq!(inl("a  \nb"), vec![t("a"), HardBreak, t("b")]);
        assert_eq!(inl("a\\\nb"), vec![t("a"), HardBreak, t("b")]);
        assert_eq!(inl("a\r\nb"), vec![t("a"), SoftBreak, t("b")]);
    }

    #[test]
    fn headings() {
        let d = parse("# One\n## Two\n### Three\n#### Four\n#NoSpace");
        assert_eq!(
            d.blocks[..3],
            [
                Block::Heading {
                    level: 1,
                    content: vec![t("One")]
                },
                Block::Heading {
                    level: 2,
                    content: vec![t("Two")]
                },
                Block::Heading {
                    level: 3,
                    content: vec![t("Three")]
                },
            ]
        );
        assert_eq!(
            d.blocks[3],
            Block::Paragraph(vec![t("#### Four"), SoftBreak, t("#NoSpace")])
        );
        assert_eq!(
            parse("# **b**").blocks,
            vec![Block::Heading {
                level: 1,
                content: vec![Bold(vec![t("b")])]
            }]
        );
    }

    #[test]
    fn blockquotes() {
        assert_eq!(
            parse("> a\n> b\nc").blocks,
            vec![
                Block::BlockQuote(vec![Block::Paragraph(vec![t("a"), SoftBreak, t("b")])]),
                Block::Paragraph(vec![t("c")]),
            ]
        );
        assert_eq!(
            parse("x\n>>> a\n\nb").blocks,
            vec![
                Block::Paragraph(vec![t("x")]),
                Block::BlockQuote(vec![
                    Block::Paragraph(vec![t("a")]),
                    Block::Paragraph(vec![t("b")]),
                ]),
            ]
        );
        assert_eq!(
            parse(">no space").blocks,
            vec![Block::Paragraph(vec![t(">no space")])]
        );
    }

    #[test]
    fn nested_quotes_are_bounded() {
        let s = "> ".repeat(50) + "deep";
        let mut blocks = parse(&s).blocks;
        let mut depth = 0;
        while let [Block::BlockQuote(inner)] = blocks.as_slice() {
            blocks = inner.clone();
            depth += 1;
        }
        assert_eq!(depth, MAX_BLOCK_DEPTH);
        assert!(matches!(blocks.as_slice(), [Block::Paragraph(_)]));
    }

    #[test]
    fn lists() {
        assert_eq!(
            parse("- a\n* b\n+ *c*").blocks,
            vec![Block::List {
                kind: ListKind::Unordered,
                items: vec![vec![t("a")], vec![t("b")], vec![Italic(vec![t("c")])]],
            }]
        );
        assert_eq!(
            parse("3. x\n4. y\n- z").blocks,
            vec![
                Block::List {
                    kind: ListKind::Ordered(3),
                    items: vec![vec![t("x")], vec![t("y")]]
                },
                Block::List {
                    kind: ListKind::Unordered,
                    items: vec![vec![t("z")]]
                },
            ]
        );
        assert_eq!(parse("1.x").blocks, vec![Block::Paragraph(vec![t("1.x")])]);
    }

    #[test]
    fn rules() {
        assert_eq!(parse("a\n---\nb").blocks[1], Block::Rule);
        assert_eq!(parse("***").blocks, vec![Block::Rule]);
    }

    #[test]
    fn code_blocks() {
        assert_eq!(
            parse("```rust\nfn main() {}\n  **x**\n```").blocks,
            vec![Block::CodeBlock {
                language: Some("rust".into()),
                code: "fn main() {}\n  **x**".into(),
            }]
        );
        assert_eq!(
            parse("```\nplain```").blocks,
            vec![Block::CodeBlock {
                language: None,
                code: "plain".into()
            }]
        );
        assert_eq!(
            parse("``` not a lang\nx\n```").blocks,
            vec![Block::CodeBlock {
                language: None,
                code: " not a lang\nx".into()
            }]
        );
        // Single-line triple backticks are inline code.
        assert_eq!(inl("```x```"), vec![Code("x".into())]);
        // Unclosed fence falls back to literal text.
        assert_eq!(inl("```rust\nfoo"), vec![t("```rust"), SoftBreak, t("foo")]);
    }

    #[test]
    fn emphasis() {
        assert_eq!(inl("**b**"), vec![Bold(vec![t("b")])]);
        assert_eq!(inl("*i*"), vec![Italic(vec![t("i")])]);
        assert_eq!(inl("_i_"), vec![Italic(vec![t("i")])]);
        assert_eq!(inl("__u__"), vec![Underline(vec![t("u")])]);
        assert_eq!(inl("~~s~~"), vec![Strikethrough(vec![t("s")])]);
        assert_eq!(inl("||sp||"), vec![Spoiler(vec![t("sp")])]);
        assert_eq!(inl("a **b** c"), vec![t("a "), Bold(vec![t("b")]), t(" c")]);
    }

    #[test]
    fn nesting() {
        assert_eq!(inl("***x***"), vec![Bold(vec![Italic(vec![t("x")])])]);
        assert_eq!(inl("___x___"), vec![Underline(vec![Italic(vec![t("x")])])]);
        assert_eq!(
            inl("*a **b** c*"),
            vec![Italic(vec![t("a "), Bold(vec![t("b")]), t(" c")])]
        );
        assert_eq!(
            inl("**a *b* c**"),
            vec![Bold(vec![t("a "), Italic(vec![t("b")]), t(" c")])]
        );
        assert_eq!(
            inl("||~~__**x**__~~||"),
            vec![Spoiler(vec![Strikethrough(vec![Underline(vec![Bold(
                vec![t("x")]
            )])])])]
        );
        assert_eq!(inl("**a\nb**"), vec![Bold(vec![t("a"), SoftBreak, t("b")])]);
    }

    #[test]
    fn deep_nesting_is_bounded() {
        let n = 200;
        let s = "||".repeat(n) + "x" + &"||".repeat(n);
        let nodes = inl(&s);
        fn depth(nodes: &[Inline]) -> usize {
            nodes
                .iter()
                .map(|n| match n {
                    Spoiler(c) => 1 + depth(c),
                    _ => 0,
                })
                .max()
                .unwrap_or(0)
        }
        assert!(depth(&nodes) <= MAX_INLINE_DEPTH);
        let mut plain = String::new();
        write_inlines(&nodes, &mut plain);
        assert!(!plain.is_empty());
    }

    #[test]
    fn malformed_delimiters_are_literal() {
        assert_eq!(inl("**open"), vec![t("**open")]);
        assert_eq!(inl("*open"), vec![t("*open")]);
        assert_eq!(inl("a * b * c"), vec![t("a * b * c")]);
        assert_eq!(inl("~single~"), vec![t("~single~")]);
        assert_eq!(inl("||"), vec![t("||")]);
        assert_eq!(inl("a ****"), vec![t("a ****")]);
        assert_eq!(inl("**a*"), vec![t("*"), Italic(vec![t("a")])]);
        assert_eq!(inl("snake_case_name"), vec![t("snake_case_name")]);
        assert_eq!(inl("`unclosed"), vec![t("`unclosed")]);
        assert_eq!(inl("[label](not a url)"), vec![t("[label](not a url)")]);
        assert_eq!(inl("[x]"), vec![t("[x]")]);
        assert_eq!(
            inl("<@abc> <#> <t:x> <:a:1>"),
            vec![t("<@abc> <#> <t:x> <:a:1>")]
        );
    }

    #[test]
    fn escapes() {
        assert_eq!(inl(r"\*not\*"), vec![t("*not*")]);
        assert_eq!(inl(r"\_\_x\_\_"), vec![t("__x__")]);
        assert_eq!(inl(r"\<@1>"), vec![t("<@1>")]);
        assert_eq!(inl(r"a\b"), vec![t(r"a\b")]);
        assert_eq!(inl(r"**a\*b**"), vec![Bold(vec![t("a*b")])]);
        assert_eq!(inl("trailing\\"), vec![t("trailing\\")]);
    }

    #[test]
    fn inline_code() {
        assert_eq!(inl("`a*b*`"), vec![Code("a*b*".into())]);
        assert_eq!(inl("`` a`b ``"), vec![Code("a`b".into())]);
        assert_eq!(inl("**`x`**"), vec![Bold(vec![Code("x".into())])]);
        assert_eq!(inl("``a`"), vec![t("``a`")]);
    }

    #[test]
    fn links_and_urls() {
        assert_eq!(
            inl("[**hi**](https://a.b/c)"),
            vec![Link {
                label: vec![Bold(vec![t("hi")])],
                url: "https://a.b/c".into()
            }]
        );
        assert_eq!(
            inl("see https://x.io/a_b*c*, ok"),
            vec![t("see "), Url("https://x.io/a_b*c*".into()), t(", ok")]
        );
        assert_eq!(
            inl("(http://x.y/z)"),
            vec![t("("), Url("http://x.y/z".into()), t(")")]
        );
        assert_eq!(inl("<https://x.y>"), vec![Url("https://x.y".into())]);
        assert_eq!(inl("xhttps://x.y"), vec![t("xhttps://x.y")]);
        assert_eq!(inl("https://"), vec![t("https://")]);
    }

    #[test]
    fn discord_tokens() {
        assert_eq!(
            inl("<@1> <@!2> <@&3> <#4>"),
            vec![
                UserMention(1),
                t(" "),
                UserMention(2),
                t(" "),
                RoleMention(3),
                t(" "),
                ChannelMention(4),
            ]
        );
        assert_eq!(
            inl("<:pog:55><a:wave:66>"),
            vec![
                Emoji {
                    name: "pog".into(),
                    id: 55,
                    animated: false
                },
                Emoji {
                    name: "wave".into(),
                    id: 66,
                    animated: true
                },
            ]
        );
        assert_eq!(
            inl("<t:1700000000> <t:1700000000:R>"),
            vec![
                Timestamp {
                    unix: 1_700_000_000,
                    style: None
                },
                t(" "),
                Timestamp {
                    unix: 1_700_000_000,
                    style: Some('R')
                },
            ]
        );
        assert_eq!(inl("<t:1:Z>"), vec![t("<t:1:Z>")]);
        assert_eq!(
            inl("<@99999999999999999999999>"),
            vec![t("<@99999999999999999999999>")]
        );
        assert_eq!(inl("**<@1>**"), vec![Bold(vec![UserMention(1)])]);
    }

    #[test]
    fn unicode() {
        assert_eq!(
            inl("**zażółć** 🎉"),
            vec![Bold(vec![t("zażółć")]), t(" 🎉")]
        );
        assert_eq!(inl("_日本_"), vec![Italic(vec![t("日本")])]);
        assert_eq!(inl("é_x_"), vec![t("é_x_")]);
        assert_eq!(inl("\\é"), vec![t("\\é")]);
    }

    #[test]
    fn plain_text() {
        let d = parse("**hi** <@1> ||secret||\n> q");
        assert_eq!(d.plain_text(), "hi @user [spoiler]\nq");
    }

    #[test]
    fn large_input_is_truncated() {
        let s = "é".repeat(MAX_INPUT_BYTES); // 2 bytes each
        let d = parse(&s);
        assert!(d.truncated);
        assert!(d.plain_text().len() <= MAX_INPUT_BYTES);
        assert!(!parse("small").truncated);
    }

    #[test]
    fn pathological_inputs_are_fast() {
        let start = std::time::Instant::now();
        for unit in [
            "*", "**a", "_", "`", "[", "<", "||", "~~", "\\", "*a ", "https://", "``x",
        ] {
            let s = unit.repeat(MAX_INPUT_BYTES / unit.len());
            let d = parse(&s);
            assert!(!d.blocks.is_empty() || unit == "\\");
        }
        assert!(start.elapsed().as_secs() < 10, "took {:?}", start.elapsed());
    }

    #[test]
    fn pseudo_random_inputs_do_not_panic() {
        let alphabet: Vec<char> = "*_~|`<>[]()\\#-> \n:@!&ta1é🎉hps/.".chars().collect();
        let mut seed: u64 = 0x2545_F491_4F6C_DD1D;
        for _ in 0..2000 {
            let mut s = String::new();
            for _ in 0..(seed % 64) {
                seed ^= seed << 13;
                seed ^= seed >> 7;
                seed ^= seed << 17;
                s.push(alphabet[(seed % alphabet.len() as u64) as usize]);
            }
            let d = parse(&s);
            assert_eq!(d, parse(&s), "non-deterministic on {s:?}");
            let _ = d.plain_text();
        }
    }
}
