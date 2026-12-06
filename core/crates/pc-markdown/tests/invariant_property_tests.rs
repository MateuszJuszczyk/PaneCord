use pc_markdown::{Block, Inline, MAX_BLOCK_DEPTH, MAX_INLINE_DEPTH, MAX_INPUT_BYTES, parse};

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn range(&mut self, lo: usize, hi: usize) -> usize {
        lo + (self.next() as usize % (hi - lo + 1))
    }
}

fn max_block_depth(blocks: &[Block]) -> usize {
    blocks
        .iter()
        .map(|b| match b {
            Block::BlockQuote(inner) => 1 + max_block_depth(inner),
            _ => 0,
        })
        .max()
        .unwrap_or(0)
}

fn max_inline_depth(inlines: &[Inline]) -> usize {
    inlines
        .iter()
        .map(|i| match i {
            Inline::Bold(c)
            | Inline::Italic(c)
            | Inline::Underline(c)
            | Inline::Strikethrough(c)
            | Inline::Spoiler(c)
            | Inline::Link { label: c, .. } => 1 + max_inline_depth(c),
            _ => 0,
        })
        .max()
        .unwrap_or(0)
}

fn max_inline_depth_blocks(blocks: &[Block]) -> usize {
    blocks
        .iter()
        .map(|b| match b {
            Block::Paragraph(c) | Block::Heading { content: c, .. } => max_inline_depth(c),
            Block::BlockQuote(bs) => max_inline_depth_blocks(bs),
            Block::List { items, .. } => {
                items.iter().map(|i| max_inline_depth(i)).max().unwrap_or(0)
            }
            Block::CodeBlock { .. } | Block::Rule => 0,
        })
        .max()
        .unwrap_or(0)
}

#[test]
fn prop_markdown_bounds_determinism_and_spoiler_concealment() {
    let mut rng = Rng(0xAA4C_D001);
    let tokens = [
        "**",
        "__",
        "~~",
        "||",
        "*",
        "_",
        "`",
        "``",
        "```",
        "\n",
        "\r\n",
        "> ",
        ">>> ",
        "# ",
        "## ",
        "### ",
        "- ",
        "1. ",
        "---",
        "[",
        "](https://ex.com)",
        "https://ex.com/(a))",
        "<@123>",
        "<:em:456>",
        "<t:1700000000:R>",
        "\\",
        "word",
        "😀",
        "żółć",
        " ",
    ];
    for _ in 0..400 {
        let len = rng.range(0, 40);
        let mut s = String::new();
        for _ in 0..len {
            s.push_str(tokens[rng.range(0, tokens.len() - 1)]);
        }
        let doc1 = parse(&s);
        let doc2 = parse(&s);
        // Determinism
        assert_eq!(doc1, doc2);
        // Truncation flag matches MAX_INPUT_BYTES
        assert_eq!(doc1.truncated, s.len() > MAX_INPUT_BYTES);
        // Depth invariants
        assert!(max_block_depth(&doc1.blocks) <= MAX_BLOCK_DEPTH);
        assert!(max_inline_depth_blocks(&doc1.blocks) <= MAX_INLINE_DEPTH);
    }

    // Multi-byte UTF-8 boundary truncation at MAX_INPUT_BYTES never panics.
    for pad in 0..4 {
        let mut s = "a".repeat(MAX_INPUT_BYTES - pad);
        s.push_str("😀😀😀");
        let doc = parse(&s);
        assert!(doc.truncated);
    }

    // Spoiler plain_text never leaks inner spoiler secret.
    for i in 0..100 {
        let secret = format!("TOPSECRET{i}");
        let input = format!("hello ||{secret}|| world");
        let plain = parse(&input).plain_text();
        assert!(!plain.contains(&secret));
        assert!(plain.contains("[spoiler]"));
    }
}
