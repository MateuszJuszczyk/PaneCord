//! A user-solved captcha, attached to the one request it answers.
//!
//! Discord answers a challenged write with `captcha_sitekey` (plus optional `captcha_rqdata`,
//! `captcha_rqtoken` and `captcha_session_id`). The web client shows hCaptcha and replays the
//! same request with the solved passcode in `X-Captcha-Key`, and the request token and session
//! id in `X-Captcha-Rqtoken` / `X-Captcha-Session-Id`. Nothing here solves a challenge: the
//! passcode always comes from the person at the keyboard, and it is used once.
//!
//! The solution travels as a task-local, so it reaches exactly the requests made inside one
//! [`with_solution`] scope and cannot leak to a concurrent request on another task.

use pc_transport::HttpHeader;
use std::future::Future;

/// The longest passcode accepted; hCaptcha tokens are a few KiB.
pub const MAX_KEY: usize = 8 * 1024;
const MAX_FIELD: usize = 2 * 1024;

/// One solved challenge, bound to the attempt that asked for it.
#[derive(Clone, PartialEq, Eq)]
pub struct Solution {
    pub key: String,
    pub rqtoken: Option<String>,
    pub session_id: Option<String>,
}

impl std::fmt::Debug for Solution {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // The passcode is a one-use credential for the account's request; never print it.
        f.debug_struct("Solution").finish_non_exhaustive()
    }
}

impl Solution {
    /// Whether every field fits a header: bounded, and free of control characters.
    pub fn is_valid(&self) -> bool {
        let clean = |value: &str, max: usize| {
            !value.is_empty() && value.len() <= max && !value.chars().any(char::is_control)
        };
        clean(&self.key, MAX_KEY)
            && self.rqtoken.as_deref().is_none_or(|v| clean(v, MAX_FIELD))
            && self
                .session_id
                .as_deref()
                .is_none_or(|v| clean(v, MAX_FIELD))
    }

    fn header_list(&self) -> Vec<HttpHeader> {
        let mut headers = vec![HttpHeader {
            name: "X-Captcha-Key".into(),
            value: self.key.clone(),
        }];
        if let Some(value) = &self.rqtoken {
            headers.push(HttpHeader {
                name: "X-Captcha-Rqtoken".into(),
                value: value.clone(),
            });
        }
        if let Some(value) = &self.session_id {
            headers.push(HttpHeader {
                name: "X-Captcha-Session-Id".into(),
                value: value.clone(),
            });
        }
        headers
    }
}

tokio::task_local! {
    static SOLUTION: Solution;
}

/// The headers of the solution in scope, or none.
pub(crate) fn headers() -> Vec<HttpHeader> {
    SOLUTION.try_with(Solution::header_list).unwrap_or_default()
}

/// Runs `future` so every request it makes carries `solution`. `None` runs it unchanged.
pub async fn with_solution<F: Future>(solution: Option<Solution>, future: F) -> F::Output {
    match solution {
        Some(solution) => SOLUTION.scope(solution, future).await,
        None => future.await,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solution() -> Solution {
        Solution {
            key: "P1_pass".into(),
            rqtoken: Some("rq".into()),
            session_id: Some("session".into()),
        }
    }

    #[tokio::test]
    async fn headers_exist_only_inside_the_scope() {
        assert!(headers().is_empty());
        let names = with_solution(Some(solution()), async {
            headers().into_iter().map(|h| h.name).collect::<Vec<_>>()
        })
        .await;
        assert_eq!(
            names,
            ["X-Captcha-Key", "X-Captcha-Rqtoken", "X-Captcha-Session-Id"]
        );
        assert!(headers().is_empty());
        assert!(with_solution(None, async { headers() }).await.is_empty());
    }

    #[tokio::test]
    async fn a_scoped_request_carries_the_headers_and_the_next_one_does_not() {
        use crate::tests::{client, response};
        let (c, fake) = client(vec![
            response(
                200,
                serde_json::json!({"guild": {"id": "1", "name": "g"}}),
                &[],
            ),
            response(
                200,
                serde_json::json!({"guild": {"id": "1", "name": "g"}}),
                &[],
            ),
        ]);
        with_solution(Some(solution()), c.join_invite("abc"))
            .await
            .unwrap();
        c.join_invite("abc").await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let has = |i: usize| {
            requests[i]
                .1
                .headers
                .iter()
                .any(|h| h.name == "X-Captcha-Key")
        };
        assert!(has(0));
        assert!(!has(1));
    }

    #[test]
    fn validation_bounds_every_field() {
        assert!(solution().is_valid());
        let mut bad = solution();
        bad.key = "a\nb".into();
        assert!(!bad.is_valid());
        bad.key = "x".repeat(MAX_KEY + 1);
        assert!(!bad.is_valid());
        let mut empty = solution();
        empty.key.clear();
        assert!(!empty.is_valid());
        let mut long = solution();
        long.rqtoken = Some("x".repeat(MAX_FIELD + 1));
        assert!(!long.is_valid());
    }

    #[test]
    fn debug_never_prints_the_passcode() {
        assert!(!format!("{:?}", solution()).contains("P1_pass"));
    }
}
