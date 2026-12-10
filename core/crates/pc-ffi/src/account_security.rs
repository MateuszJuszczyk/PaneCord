//! Email, password, username, two-factor and account removal calls for the signed-in account.
use crate::{CaptchaSolution, CoreError, PaneClient, captcha, rest_error, rt};
use pc_http::account_security::Confirmation;

/// The password, and a code when the account has two-factor authentication on.
#[derive(Clone, uniffi::Record)]
pub struct SecurityConfirmation {
    pub password: String,
    pub code: Option<String>,
}
impl From<SecurityConfirmation> for Confirmation {
    fn from(value: SecurityConfirmation) -> Self {
        Self {
            password: value.password,
            code: value.code.filter(|code| !code.is_empty()),
        }
    }
}

#[derive(Clone, uniffi::Record)]
pub struct BackupCodeView {
    pub code: String,
    pub consumed: bool,
}

/// Private account facts the security pane shows.
#[derive(Clone, uniffi::Record)]
pub struct SecurityStatusView {
    pub email: Option<String>,
    pub mfa_enabled: bool,
    pub verified: bool,
    pub phone: Option<String>,
}

/// What a security write returned. A new `token` replaces the stored one: Discord retires the
/// old token when the password or two-factor setting changes.
#[derive(Clone, uniffi::Record)]
pub struct SecurityChangeView {
    pub token: Option<String>,
    pub backup_codes: Vec<BackupCodeView>,
}
impl From<pc_http::account_security::SecurityChange> for SecurityChangeView {
    fn from(value: pc_http::account_security::SecurityChange) -> Self {
        Self {
            token: value.token,
            backup_codes: value.backup_codes.into_iter().map(Into::into).collect(),
        }
    }
}
impl From<pc_http::account_security::BackupCode> for BackupCodeView {
    fn from(value: pc_http::account_security::BackupCode) -> Self {
        Self {
            code: value.code,
            consumed: value.consumed,
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn account_security_status(&self) -> Result<SecurityStatusView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let status = rest
                .security_status()
                .await
                .map_err(|e| rest_error(e, &changes))?;
            Ok(SecurityStatusView {
                email: status.email,
                mfa_enabled: status.mfa_enabled,
                verified: status.verified,
                phone: status.phone,
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn change_account_email(
        &self,
        confirm: SecurityConfirmation,
        email: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<SecurityChangeView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(captcha, rest.change_email(&confirm.into(), &email))
                .await
                .map(Into::into)
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn change_account_password(
        &self,
        confirm: SecurityConfirmation,
        new_password: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<SecurityChangeView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(
                captcha,
                rest.change_password(&confirm.into(), &new_password),
            )
            .await
            .map(Into::into)
            .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn change_account_username(
        &self,
        confirm: SecurityConfirmation,
        username: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<SecurityChangeView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(captcha, rest.change_username(&confirm.into(), &username))
                .await
                .map(Into::into)
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn enable_totp(
        &self,
        password: String,
        secret: String,
        code: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<SecurityChangeView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(captcha, rest.enable_totp(&password, &secret, &code))
                .await
                .map(Into::into)
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn disable_totp(
        &self,
        code: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<SecurityChangeView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(captcha, rest.disable_totp(&code))
                .await
                .map(Into::into)
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn account_backup_codes(
        &self,
        password: String,
        regenerate: bool,
        captcha: Option<CaptchaSolution>,
    ) -> Result<Vec<BackupCodeView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            captcha::scoped(captcha, rest.backup_codes(&password, regenerate))
                .await
                .map(|codes| codes.into_iter().map(Into::into).collect())
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Disable (`delete == false`) or delete the account.
    pub async fn remove_account(
        &self,
        confirm: SecurityConfirmation,
        delete: bool,
        captcha: Option<CaptchaSolution>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let confirm = confirm.into();
            let result = captcha::scoped(captcha, async {
                if delete {
                    rest.delete_account(&confirm).await
                } else {
                    rest.disable_account(&confirm).await
                }
            })
            .await;
            result.map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}
