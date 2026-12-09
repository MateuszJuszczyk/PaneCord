//! The account facts that decide which Go Live qualities Discord accepts.
use crate::*;

/// The account's Nitro subscription and, for a server call, that server's boost level.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceQualityEntitlement {
    /// 0 none, 1 Nitro Classic, 2 Nitro, 3 Nitro Basic.
    pub premium_type: u8,
    /// Server boost level 0...3. Zero for a direct-message call or an unknown server.
    pub guild_premium_tier: u8,
}

fn project_entitlement(
    snapshot: &pc_account::AccountSnapshot,
    guild: Option<u64>,
) -> VoiceQualityEntitlement {
    let small = |value: Option<u64>| value.and_then(|v| u8::try_from(v).ok()).unwrap_or(0);
    let premium_type = small(snapshot.current_user().and_then(|user| user.premium_type));
    let guild_premium_tier = small(
        guild
            .filter(|id| *id != 0)
            .and_then(|id| snapshot.guilds.get(&id.to_string()))
            .and_then(|guild| guild.premium_tier),
    );
    VoiceQualityEntitlement {
        premium_type,
        guild_premium_tier,
    }
}

#[uniffi::export]
impl PaneClient {
    /// Reads the projection only; never touches the network.
    pub fn voice_quality_entitlement(&self, guild: Option<u64>) -> VoiceQualityEntitlement {
        self.account
            .with_snapshot(|snapshot| project_entitlement(snapshot, guild))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn entitlement_reads_the_account_premium_type_and_the_server_boost_tier() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "user": {"id": "1", "username": "me", "premium_type": 2},
                "guilds": [{"id": "5", "name": "Boosted", "premium_tier": 2}],
            }))
            .unwrap();
        let snapshot = account.snapshot();
        assert_eq!(
            project_entitlement(&snapshot, Some(5)),
            VoiceQualityEntitlement {
                premium_type: 2,
                guild_premium_tier: 2
            }
        );
        assert_eq!(project_entitlement(&snapshot, None).guild_premium_tier, 0);
        assert_eq!(
            project_entitlement(&snapshot, Some(9)).guild_premium_tier,
            0
        );
        account
            .apply_dispatch("GUILD_UPDATE", json!({"id": "5", "premium_tier": 3}))
            .unwrap();
        assert_eq!(
            project_entitlement(&account.snapshot(), Some(5)).guild_premium_tier,
            3
        );
    }
}
