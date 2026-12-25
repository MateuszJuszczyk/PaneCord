use crate::{CoreError, PaneClient, asset_hash, rest_error, rt};
use pc_http::account_profile::AccountProfilePatch;

#[derive(uniffi::Record)]
pub struct AccountProfileView {
    pub bio: String,
    pub pronouns: String,
    pub accent_color: Option<u32>,
    pub can_edit_accent_color: bool,
    pub banner_url: Option<String>,
}

#[derive(uniffi::Enum)]
pub enum ProfileAccentChange {
    Set { rgb: u32 },
    Clear,
}

#[derive(uniffi::Record)]
pub struct AccountProfilePatchView {
    pub bio: Option<String>,
    pub pronouns: Option<String>,
    pub accent_color: Option<ProfileAccentChange>,
}

/// One server's boost facts. `None` means Discord has not reported the value.
#[derive(Debug, PartialEq, uniffi::Record)]
pub struct GuildBoostView {
    pub id: u64,
    pub name: String,
    pub premium_tier: Option<u8>,
    pub premium_subscription_count: Option<u64>,
}

/// The account's Nitro tier and the boost state of its servers, as the gateway last reported.
#[derive(Debug, uniffi::Record)]
pub struct NitroBoostsStatusView {
    /// 0 none, 1 Nitro Classic, 2 Nitro, 3 Nitro Basic; `None` before the gateway reports it.
    pub premium_type: Option<u8>,
    pub guilds: Vec<GuildBoostView>,
}

fn project_nitro_boosts(snapshot: &pc_account::AccountSnapshot) -> NitroBoostsStatusView {
    NitroBoostsStatusView {
        premium_type: snapshot.premium_type,
        guilds: snapshot
            .guilds
            .values()
            .filter(|guild| !guild.unavailable)
            .filter_map(|guild| {
                Some(GuildBoostView {
                    id: guild.id.parse().ok()?,
                    name: guild.name.clone()?,
                    premium_tier: guild.premium_tier.and_then(|tier| u8::try_from(tier).ok()),
                    premium_subscription_count: guild.premium_subscription_count,
                })
            })
            .collect(),
    }
}

#[uniffi::export]
impl PaneClient {
    /// Reads the projection only: no request is made and nothing can be bought or changed.
    pub fn nitro_boosts_status(&self) -> NitroBoostsStatusView {
        self.account.with_snapshot(project_nitro_boosts)
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Read or edit global metadata for the active account only.
    pub async fn account_profile(
        &self,
        user: u64,
        patch: Option<AccountProfilePatchView>,
    ) -> Result<AccountProfileView, CoreError> {
        let rest = self.rest_client()?;
        if user == 0 || self.navigation.user_id() != Some(user) {
            return Err(CoreError::Cancelled);
        }
        let changes = self.hub.clone();
        rt().spawn(async move {
            let result = match patch {
                Some(patch) => {
                    let accent_color = patch.accent_color.map(|change| match change {
                        ProfileAccentChange::Set { rgb } => Some(rgb),
                        ProfileAccentChange::Clear => None,
                    });
                    rest.modify_current_profile(
                        user,
                        AccountProfilePatch {
                            bio: patch.bio,
                            pronouns: patch.pronouns,
                            accent_color,
                        },
                    )
                    .await
                }
                None => rest.current_profile(user).await,
            };
            let profile = result.map_err(|error| rest_error(error, &changes))?;
            Ok(AccountProfileView {
                bio: profile.bio,
                pronouns: profile.pronouns,
                accent_color: profile.accent_color,
                can_edit_accent_color: profile.can_edit_accent_color,
                banner_url: profile.banner.filter(|hash| asset_hash(hash)).map(|hash| {
                    format!("https://cdn.discordapp.com/banners/{user}/{hash}.webp?size=512")
                }),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn nitro_boosts_reports_the_tier_and_boost_count_of_each_server() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "user": {"id": "1", "username": "me", "premium_type": 2},
                "guilds": [
                    {"id": "5", "properties": {"name": "Boosted", "premium_tier": 2},
                     "premium_subscription_count": 9},
                    {"id": "6", "name": "Unreported"}
                ]
            }))
            .unwrap();
        let status = project_nitro_boosts(&account.snapshot());
        assert_eq!(status.premium_type, Some(2));
        assert_eq!(
            status.guilds,
            [
                GuildBoostView {
                    id: 5,
                    name: "Boosted".into(),
                    premium_tier: Some(2),
                    premium_subscription_count: Some(9),
                },
                GuildBoostView {
                    id: 6,
                    name: "Unreported".into(),
                    premium_tier: None,
                    premium_subscription_count: None,
                },
            ]
        );

        account
            .apply_dispatch(
                "GUILD_UPDATE",
                json!({"id": "5", "premium_subscription_count": 14}),
            )
            .unwrap();
        let status = project_nitro_boosts(&account.snapshot());
        assert_eq!(status.guilds[0].premium_subscription_count, Some(14));
        assert_eq!(status.guilds[0].premium_tier, Some(2));
    }
}
