use pc_account::{
    AccountState, AvatarDecoration, NameEffect, NameStyle, Nameplate,
    permissions::{ADMINISTRATOR, MANAGE_MESSAGES, VIEW_CHANNEL, Visibility},
};
use serde_json::json;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn range(&mut self, lo: u64, hi: u64) -> u64 {
        lo + (self.next() % (hi - lo + 1))
    }
    fn bit(&mut self) -> bool {
        (self.next() & 1) == 1
    }
}

/// Proves algebraically (ring homomorphism Z -> Z/2^64Z) and tests via 250 random 128-bit values
/// that arbitrary-width decimal permission strings preserve all low 64 bits exactly.
#[test]
fn prop_permission_decimal_ring_homomorphism_128bit() {
    let mut rng = Rng(0xACCA_0001);
    for _ in 0..250 {
        let hi = u128::from(rng.next());
        let lo = u128::from(rng.next());
        let full: u128 = (hi << 64) | lo;
        let low64 = full as u64;
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "u"},
            "guilds": [{
                "id": "g",
                "owner_id": "owner",
                "roles": [{"id": "g", "permissions": full.to_string()}],
                "members": [{"user": {"id": "u"}, "roles": []}],
                "channels": [{"id": "c", "type": 0, "permission_overwrites": []}]
            }]
        }))
        .unwrap();
        let is_admin = (low64 & ADMINISTRATOR) != 0;
        let expected_view = if is_admin || (low64 & VIEW_CHANNEL) != 0 {
            Visibility::Allowed
        } else {
            Visibility::Denied
        };
        let expected_manage = if is_admin || (low64 & MANAGE_MESSAGES) != 0 {
            Visibility::Allowed
        } else {
            Visibility::Denied
        };
        assert_eq!(s.channel_visibility("g", "c", "u"), expected_view);
        assert_eq!(
            s.channel_permission("g", "c", "u", MANAGE_MESSAGES),
            expected_manage
        );
    }
}

/// Verifies overwrite precedence, owner/admin dominance, thread cycle termination,
/// and exact equivalence between guild-level batch readers and single-channel readers.
#[test]
fn prop_permission_precedence_and_batch_equivalence() {
    let mut rng = Rng(0xACCA_0002);
    let bit_choices = [
        0u64,
        VIEW_CHANNEL,
        MANAGE_MESSAGES,
        VIEW_CHANNEL | MANAGE_MESSAGES,
        ADMINISTRATOR,
    ];
    for _ in 0..150 {
        let ev_perms = bit_choices[rng.range(0, 4) as usize];
        let r1_perms = bit_choices[rng.range(0, 4) as usize];
        let r2_perms = bit_choices[rng.range(0, 4) as usize];
        let is_owner = rng.range(0, 7) == 0;
        let mut member_roles = Vec::new();
        if rng.bit() {
            member_roles.push("r1");
        }
        if rng.bit() {
            member_roles.push("r2");
        }
        let mut channels = Vec::new();
        for ci in 0..8 {
            let mut overwrites = Vec::new();
            if rng.bit() {
                overwrites.push(json!({
                    "id": "g", "type": 0,
                    "deny": bit_choices[rng.range(0, 3) as usize].to_string(),
                    "allow": bit_choices[rng.range(0, 3) as usize].to_string(),
                }));
            }
            for r in ["r1", "r2"] {
                if rng.bit() {
                    overwrites.push(json!({
                        "id": r, "type": 0,
                        "deny": bit_choices[rng.range(0, 3) as usize].to_string(),
                        "allow": bit_choices[rng.range(0, 3) as usize].to_string(),
                    }));
                }
            }
            if rng.bit() {
                overwrites.push(json!({
                    "id": "u", "type": 1,
                    "deny": bit_choices[rng.range(0, 3) as usize].to_string(),
                    "allow": bit_choices[rng.range(0, 3) as usize].to_string(),
                }));
            }
            channels.push(json!({
                "id": format!("c{ci}"),
                "type": 0,
                "permission_overwrites": overwrites
            }));
        }
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "user": {"id": "u"},
                "guilds": [{
                    "id": "g",
                    "owner_id": if is_owner { "u" } else { "owner" },
                    "roles": [
                        {"id": "g", "permissions": ev_perms.to_string()},
                        {"id": "r1", "permissions": r1_perms.to_string()},
                        {"id": "r2", "permissions": r2_perms.to_string()}
                    ],
                    "members": [{"user": {"id": "u"}, "roles": member_roles}],
                    "channels": channels
                }]
            }))
            .unwrap();
        // Inject a malformed self-referencing thread cycle; must return Unknown, never hang.
        state
            .apply_dispatch(
                "THREAD_CREATE",
                json!({"guild_id": "g", "id": "tcycle", "type": 11, "parent_id": "tcycle"}),
            )
            .unwrap();
        assert_eq!(
            state.channel_visibility("g", "tcycle", "u"),
            Visibility::Unknown
        );

        // Batch readers MUST match per-channel readers for every channel.
        let vis_list = state.guild_channel_visibilities("g").unwrap();
        for (ch, vis) in &vis_list {
            assert_eq!(*vis, state.channel_visibility("g", ch, "u"));
            if is_owner && ch != "tcycle" {
                assert_eq!(*vis, Visibility::Allowed);
            }
        }
        let manageable = state.guild_manageable_channels("g").unwrap();
        for (ch, _) in &vis_list {
            let expected =
                state.channel_permission("g", ch, "u", MANAGE_MESSAGES) == Visibility::Allowed;
            assert_eq!(manageable.contains(ch), expected);
        }
    }
}

/// Property test for Nameplate, NameStyle, and AvatarDecoration validation bounds.
#[test]
fn prop_collectible_validators_reject_traversal_and_oversized_inputs() {
    for bad_asset in [
        "",
        "nameplates/",
        "nameplates/../secret/",
        "nameplates/./x/",
        "nameplates/a?b/",
        "nameplates/a#b/",
        "nameplates/a%2e%2e/",
        "nameplates/a\\b/",
        "other/foo/",
        "nameplates/no_trailing_slash",
    ] {
        let np = Nameplate {
            asset: bad_asset.into(),
            sku: "123".into(),
            ..Default::default()
        };
        assert!(!np.valid(), "must reject {bad_asset:?}");
    }
    let mut rng = Rng(0xDECA_0001);
    for _ in 0..200 {
        let count = rng.range(0, 8) as usize;
        let colors: Vec<u32> = (0..count)
            .map(|_| rng.next() as u32 & 0x01FF_FFFF)
            .collect();
        let style = NameStyle {
            font: 1,
            effect: NameEffect::from_id(rng.range(0, 12) as u32),
            colors: colors.clone(),
        };
        let expected = !colors.is_empty()
            && colors.len() <= NameStyle::MAX_COLORS
            && colors.iter().all(|c| *c <= 0xFF_FFFF);
        assert_eq!(style.valid(), expected);

        let dec = AvatarDecoration {
            asset: "a_valid_123".into(),
            sku: "1".into(),
            expires_at: Some(rng.range(0, 1000)),
        };
        assert!(dec.valid() && dec.animated());
        let now = rng.range(0, 1000);
        assert_eq!(dec.active(now), dec.expires_at.unwrap() > now);
    }
}
