//! Account security routes: credentials, two-factor authentication and account removal.
//!
//! Every call is one attempt (`request_once`): a sensitive write is never replayed by the
//! rate-limit loop. Passwords and codes only live in the request body; they are never logged and
//! never copied into an error. Routes follow Discord's web client as documented by the
//! unofficial userdoccers notes; none was exercised against a live account here.
use crate::{Error, HttpClient};
use serde::Deserialize;
use serde_json::{Map, Value, json};

const MAX_PASSWORD: usize = 1024;
const MAX_EMAIL: usize = 256;
/// A TOTP secret is 16 base32 characters; 32 leaves room for a longer one.
const MAX_SECRET: usize = 32;

/// What proves the owner is present: the password, and a code when the account has 2FA.
#[derive(Clone)]
pub struct Confirmation {
    pub password: String,
    pub code: Option<String>,
}
impl std::fmt::Debug for Confirmation {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Confirmation").finish_non_exhaustive()
    }
}
impl Confirmation {
    fn valid(&self) -> bool {
        !self.password.is_empty()
            && self.password.len() <= MAX_PASSWORD
            && self.code.as_deref().is_none_or(valid_code)
    }
    fn body(&self) -> Map<String, Value> {
        let mut body = Map::new();
        body.insert("password".into(), self.password.clone().into());
        if let Some(code) = &self.code {
            body.insert("code".into(), code.clone().into());
        }
        body
    }
}

/// Six digits from an authenticator or eight letters and digits from a backup code.
fn valid_code(code: &str) -> bool {
    matches!(code.len(), 6 | 8) && code.chars().all(|c| c.is_ascii_alphanumeric())
}

/// A backup code and whether it was already spent.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct BackupCode {
    pub code: String,
    #[serde(default)]
    pub consumed: bool,
}

/// The result of a write that may rotate the session: a changed password or two-factor setting
/// makes Discord issue a new token and retire the old one.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SecurityChange {
    pub token: Option<String>,
    pub backup_codes: Vec<BackupCode>,
}

#[derive(Deserialize, Default)]
struct Rotated {
    token: Option<String>,
    #[serde(default)]
    backup_codes: Vec<BackupCode>,
}
impl From<Rotated> for SecurityChange {
    fn from(value: Rotated) -> Self {
        Self {
            token: value.token.filter(|t| !t.is_empty()),
            backup_codes: value.backup_codes,
        }
    }
}

fn valid_email(email: &str) -> bool {
    let Some((local, domain)) = email.split_once('@') else {
        return false;
    };
    email.len() <= MAX_EMAIL
        && !local.is_empty()
        && domain.contains('.')
        && !email.chars().any(|c| c.is_control() || c.is_whitespace())
}

/// The private account fields the security pane shows. `GET /users/@me` is the only route that
/// returns them; the gateway projection does not keep them.
#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize)]
pub struct SecurityStatus {
    pub email: Option<String>,
    #[serde(default)]
    pub mfa_enabled: bool,
    #[serde(default)]
    pub verified: bool,
    pub phone: Option<String>,
}

impl HttpClient {
    /// Email, verification and 2FA state of the signed-in account.
    pub async fn security_status(&self) -> Result<SecurityStatus, Error> {
        self.request_once("GET", "/users/@me".into(), None).await
    }

    async fn security_patch(&self, body: Map<String, Value>) -> Result<SecurityChange, Error> {
        let reply: Option<Rotated> = self
            .request_once(
                "PATCH",
                "/users/@me".into(),
                Some(Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        Ok(reply.unwrap_or_default().into())
    }

    /// Changes the account's email address.
    pub async fn change_email(
        &self,
        confirm: &Confirmation,
        email: &str,
    ) -> Result<SecurityChange, Error> {
        if !confirm.valid() || !valid_email(email) {
            return Err(Error::InvalidProfile);
        }
        let mut body = confirm.body();
        body.insert("email".into(), email.into());
        self.security_patch(body).await
    }

    /// Changes the password. Discord answers with a new token.
    pub async fn change_password(
        &self,
        confirm: &Confirmation,
        new_password: &str,
    ) -> Result<SecurityChange, Error> {
        if !confirm.valid()
            || !(8..=MAX_PASSWORD).contains(&new_password.chars().count())
            || new_password == confirm.password
        {
            return Err(Error::InvalidProfile);
        }
        let mut body = confirm.body();
        body.insert("new_password".into(), new_password.into());
        self.security_patch(body).await
    }

    /// Changes the username. Needs the password; the display name is edited elsewhere.
    pub async fn change_username(
        &self,
        confirm: &Confirmation,
        username: &str,
    ) -> Result<SecurityChange, Error> {
        crate::validate_username(username)?;
        if !confirm.valid() {
            return Err(Error::InvalidProfile);
        }
        let mut body = confirm.body();
        body.insert("username".into(), username.into());
        self.security_patch(body).await
    }

    /// Turns authenticator-app 2FA on. `secret` is the base32 key the QR code carries and `code`
    /// the first code the app shows for it. Discord returns the backup codes and a new token.
    pub async fn enable_totp(
        &self,
        password: &str,
        secret: &str,
        code: &str,
    ) -> Result<SecurityChange, Error> {
        if password.is_empty()
            || password.len() > MAX_PASSWORD
            || secret.is_empty()
            || secret.len() > MAX_SECRET
            || !secret.chars().all(|c| matches!(c, 'A'..='Z' | '2'..='7'))
            || code.len() != 6
            || !code.chars().all(|c| c.is_ascii_digit())
        {
            return Err(Error::InvalidProfile);
        }
        let reply: Rotated = self
            .request_once(
                "POST",
                "/users/@me/mfa/totp/enable".into(),
                Some(
                    json!({"password": password, "secret": secret, "code": code})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        Ok(reply.into())
    }

    /// Turns authenticator-app 2FA off. `code` is a current code or an unused backup code.
    pub async fn disable_totp(&self, code: &str) -> Result<SecurityChange, Error> {
        if !valid_code(code) {
            return Err(Error::InvalidProfile);
        }
        let reply: Option<Rotated> = self
            .request_once(
                "POST",
                "/users/@me/mfa/totp/disable".into(),
                Some(json!({ "code": code }).to_string().into_bytes()),
            )
            .await?;
        Ok(reply.unwrap_or_default().into())
    }

    /// Reads the backup codes, or replaces them all when `regenerate` is set.
    pub async fn backup_codes(
        &self,
        password: &str,
        regenerate: bool,
    ) -> Result<Vec<BackupCode>, Error> {
        if password.is_empty() || password.len() > MAX_PASSWORD {
            return Err(Error::InvalidProfile);
        }
        let reply: Rotated = self
            .request_once(
                "POST",
                "/users/@me/mfa/codes-verification".into(),
                Some(
                    json!({"password": password, "regenerate": regenerate})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        if reply.backup_codes.is_empty() {
            return Err(Error::InvalidResponse);
        }
        Ok(reply.backup_codes)
    }

    /// Disables the account. It can be reactivated by signing in again.
    pub async fn disable_account(&self, confirm: &Confirmation) -> Result<(), Error> {
        self.remove_account("/users/@me/disable", confirm).await
    }

    /// Schedules the account for deletion.
    pub async fn delete_account(&self, confirm: &Confirmation) -> Result<(), Error> {
        self.remove_account("/users/@me/delete", confirm).await
    }

    async fn remove_account(&self, path: &str, confirm: &Confirmation) -> Result<(), Error> {
        if !confirm.valid() {
            return Err(Error::InvalidProfile);
        }
        let _: Option<Value> = self
            .request_once(
                "POST",
                path.into(),
                Some(Value::Object(confirm.body()).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};

    fn confirm() -> Confirmation {
        Confirmation {
            password: "hunter2hunter2".into(),
            code: None,
        }
    }
    fn body(fake: &crate::tests::Fake, index: usize) -> Value {
        let requests = fake.requests.lock().unwrap();
        serde_json::from_slice(requests[index].1.body.as_ref().unwrap()).unwrap()
    }

    #[tokio::test]
    async fn a_password_change_sends_both_passwords_and_returns_the_new_token() {
        let (c, fake) = client(vec![response(200, json!({"id": "1", "token": "new"}), &[])]);
        let change = c
            .change_password(&confirm(), "a-brand-new-password")
            .await
            .unwrap();
        assert_eq!(change.token.as_deref(), Some("new"));
        let sent = body(&fake, 0);
        assert_eq!(sent["password"], "hunter2hunter2");
        assert_eq!(sent["new_password"], "a-brand-new-password");
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PATCH");
        assert!(requests[0].1.url.ends_with("/users/@me"));
    }

    #[tokio::test]
    async fn the_status_reads_the_private_fields() {
        let (c, _) = client(vec![response(
            200,
            json!({"id": "1", "email": "a@example.com", "mfa_enabled": true, "verified": true}),
            &[],
        )]);
        let status = c.security_status().await.unwrap();
        assert!(status.mfa_enabled && status.verified);
        assert_eq!(status.email.as_deref(), Some("a@example.com"));
        assert_eq!(status.phone, None);
    }

    #[tokio::test]
    async fn email_and_username_changes_validate_before_sending() {
        let (c, fake) = client(vec![]);
        assert!(c.change_email(&confirm(), "not-an-email").await.is_err());
        assert!(c.change_username(&confirm(), "Upper Case").await.is_err());
        assert!(c.change_password(&confirm(), "short").await.is_err());
        assert!(
            c.change_password(&confirm(), "hunter2hunter2")
                .await
                .is_err()
        );
        let mut empty = confirm();
        empty.password.clear();
        assert!(c.change_email(&empty, "a@example.com").await.is_err());
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_mfa_code_rides_along_when_given() {
        let (c, fake) = client(vec![response(200, json!({}), &[])]);
        let mut with_code = confirm();
        with_code.code = Some("123456".into());
        c.change_email(&with_code, "a@example.com").await.unwrap();
        let sent = body(&fake, 0);
        assert_eq!(sent["code"], "123456");
        assert_eq!(sent["email"], "a@example.com");
    }

    #[tokio::test]
    async fn enabling_totp_returns_backup_codes() {
        let (c, fake) = client(vec![response(
            200,
            json!({"token": "t", "backup_codes": [{"user_id": "1", "code": "abcd1234", "consumed": false}]}),
            &[],
        )]);
        let change = c
            .enable_totp("hunter2hunter2", "JBSWY3DPEHPK3PXP", "123456")
            .await
            .unwrap();
        assert_eq!(change.backup_codes[0].code, "abcd1234");
        assert_eq!(change.token.as_deref(), Some("t"));
        let sent = body(&fake, 0);
        assert_eq!(sent["secret"], "JBSWY3DPEHPK3PXP");
        assert!(
            c.enable_totp("p", "jbswy3dp", "123456").await.is_err(),
            "a lower-case secret is not base32"
        );
        assert!(
            c.enable_totp("p", "JBSWY3DPEHPK3PXP", "12345")
                .await
                .is_err()
        );
    }

    #[tokio::test]
    async fn backup_codes_regenerate_flag_and_empty_answer() {
        let (c, fake) = client(vec![
            response(
                200,
                json!({"backup_codes": [{"code": "aaaa1111", "consumed": true}]}),
                &[],
            ),
            response(200, json!({"backup_codes": []}), &[]),
        ]);
        let codes = c.backup_codes("hunter2hunter2", true).await.unwrap();
        assert_eq!(
            codes,
            [BackupCode {
                code: "aaaa1111".into(),
                consumed: true
            }]
        );
        assert_eq!(body(&fake, 0)["regenerate"], true);
        assert!(matches!(
            c.backup_codes("hunter2hunter2", false).await,
            Err(Error::InvalidResponse)
        ));
    }

    #[tokio::test]
    async fn disabling_and_deleting_post_to_their_own_routes() {
        let (c, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(200, json!({}), &[]),
        ]);
        c.disable_account(&confirm()).await.unwrap();
        c.delete_account(&confirm()).await.unwrap();
        c.disable_totp("123456").await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert!(requests[0].1.url.ends_with("/users/@me/disable"));
        assert!(requests[1].1.url.ends_with("/users/@me/delete"));
        assert!(requests[2].1.url.ends_with("/mfa/totp/disable"));
    }

    #[test]
    fn debug_hides_the_password() {
        assert!(!format!("{:?}", confirm()).contains("hunter2"));
    }
}
