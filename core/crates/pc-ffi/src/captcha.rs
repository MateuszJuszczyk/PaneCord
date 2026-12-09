//! The passcode a person solved for a Discord captcha challenge, carried back from the UI so
//! the one request it answers can be replayed. The challenge itself reaches the UI inside
//! `CoreError::CaptchaRequired` and `LoginFailure::CaptchaRequired`.

/// A solved hCaptcha passcode with the request token and session id of its challenge.
#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct CaptchaSolution {
    pub key: String,
    pub rqtoken: Option<String>,
    pub session_id: Option<String>,
}

impl std::fmt::Debug for CaptchaSolution {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CaptchaSolution").finish_non_exhaustive()
    }
}

impl From<CaptchaSolution> for pc_http::captcha::Solution {
    fn from(solution: CaptchaSolution) -> Self {
        Self {
            key: solution.key,
            rqtoken: solution.rqtoken,
            session_id: solution.session_id,
        }
    }
}

impl From<CaptchaSolution> for pc_auth::login::CaptchaAnswer {
    fn from(solution: CaptchaSolution) -> Self {
        Self {
            key: solution.key,
            rqtoken: solution.rqtoken,
            session_id: solution.session_id,
        }
    }
}

/// Runs one REST call with the solution attached to the requests it makes. A malformed
/// passcode never leaves the machine: the call fails as an invalid request instead.
pub(crate) async fn scoped<T>(
    solution: Option<CaptchaSolution>,
    call: impl std::future::Future<Output = Result<T, pc_http::Error>>,
) -> Result<T, pc_http::Error> {
    let solution = solution.map(pc_http::captcha::Solution::from);
    if solution.as_ref().is_some_and(|s| !s.is_valid()) {
        return Err(pc_http::Error::InvalidResponse);
    }
    pc_http::captcha::with_solution(solution, call).await
}
