use pc_model::links::{LinkTarget, parse_link};

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
}

#[test]
fn prop_link_parser_round_trip_and_authority_isolation() {
    let mut rng = Rng(0x114C_5001);
    for _ in 0..300 {
        let g = rng.next().max(1);
        let c = rng.next().max(1);
        let m = rng.next().max(1);
        assert_eq!(
            parse_link(&format!("https://discord.com/channels/{g}/{c}/{m}")),
            Some(LinkTarget::Channel {
                guild: g,
                channel: c,
                message: Some(m)
            })
        );
        assert_eq!(
            parse_link(&format!("discord://-/channels/@me/{c}/{m}")),
            Some(LinkTarget::DirectMessage {
                channel: c,
                message: Some(m)
            })
        );
        assert_eq!(
            parse_link(&format!("https://canary.discord.com/users/{g}")),
            Some(LinkTarget::User { user: g })
        );
    }

    // Counterexamples previously accepted before authority/DNS hardening:
    for spoofed in [
        "https://evil.com?@discord.com/channels/5/7",
        "https://evil.com#@discord.com/channels/5/7",
        "https://.discord.com/channels/5/7",
        "https://a..discord.com/channels/5/7",
        "https://-bad.discord.com/channels/5/7",
        "https://bad-.discord.com/channels/5/7",
        "https://a b.discord.com/channels/5/7",
    ] {
        assert_eq!(
            parse_link(spoofed),
            None,
            "must reject spoofed URL {spoofed}"
        );
    }
}
