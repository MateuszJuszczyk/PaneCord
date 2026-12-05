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
