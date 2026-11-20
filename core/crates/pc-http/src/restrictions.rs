//! Bounded local reactions to documented account-restriction error codes.
//!
//! Discord answers a few writes with a JSON `code` that means "not now" or "not
//! this person" rather than a generic rejection. Reporting them as their own
//! errors lets the UI say what happened, and holding the route locally stops a
//! retry from making the restriction worse. Nothing here retries a request and
//! nothing here reads a route the service did not already refuse.

use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

use crate::Error;

/// Opening direct messages faster than the service allows.
pub const OPENING_TOO_FAST: i64 = 40003;
/// The recipient does not accept messages from this account.
pub const NOT_MESSAGEABLE: i64 = 50007;

/// Hold applied after [`OPENING_TOO_FAST`] when the answer carries no usable
/// delay. A local, conservative choice; the service documents none.
pub const OPENING_HOLD: Duration = Duration::from_secs(10 * 60);
/// The longest hold a service-supplied delay may start.
pub const MAX_OPENING_HOLD: Duration = Duration::from_secs(60 * 60);
/// Conversations remembered as unreachable, oldest dropped first.
pub const MAX_UNREACHABLE: usize = 64;

/// The route that opens a direct message.
const OPEN_DM: &str = "/users/@me/channels";

/// One documented restriction, with the delay it holds for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Restriction {
    /// Opening direct messages too fast; the route frees after the delay.
    OpeningTooFast { retry_after_ms: u64 },
    /// The recipient refuses messages from this account.
    NotMessageable,
}

impl Restriction {
    /// The restriction a documented error code stands for, if it is one.
    ///
    /// `retry_after_ms` is the service's own delay when it sent one; anything
    /// absent, zero or longer than [`MAX_OPENING_HOLD`] is clamped.
    pub fn from_code(code: Option<i64>, retry_after_ms: Option<u64>) -> Option<Self> {
        match code? {
            OPENING_TOO_FAST => Some(Self::OpeningTooFast {
                retry_after_ms: opening_hold(retry_after_ms),
            }),
            NOT_MESSAGEABLE => Some(Self::NotMessageable),
            _ => None,
        }
    }

    /// The error this restriction is reported as.
    pub fn error(self) -> Error {
        match self {
            Self::OpeningTooFast { retry_after_ms } => Error::OpeningDmsTooFast { retry_after_ms },
            Self::NotMessageable => Error::NotMessageable,
        }
    }
}

/// The hold a `40003` starts, clamped to the local ceiling.
fn opening_hold(retry_after_ms: Option<u64>) -> u64 {
    let ceiling = MAX_OPENING_HOLD.as_millis().min(u128::from(u64::MAX)) as u64;
    match retry_after_ms.filter(|ms| *ms > 0) {
        Some(ms) => ms.min(ceiling),
        None => OPENING_HOLD.as_millis().min(u128::from(u64::MAX)) as u64,
    }
}

/// The conversation a message create addresses, if the route is one.
pub fn message_channel(method: &str, path: &str) -> Option<u64> {
    if method != "POST" {
        return None;
    }
    let path = path.split_once('?').map_or(path, |(path, _)| path);
    path.strip_prefix("/channels/")?
        .strip_suffix("/messages")?
        .parse()
        .ok()
}

/// Local memory of the restrictions the service reported.
///
/// A hold is per client, so signing out and back in starts clean.
#[derive(Default)]
pub struct Restrictions {
    /// When opening a direct message frees again.
    opening_until: Option<Instant>,
    /// Conversations that answered [`NOT_MESSAGEABLE`], oldest first.
    unreachable: VecDeque<u64>,
}

impl Restrictions {
    /// Refuses a write an earlier answer put on hold, before any request is made.
    pub fn check(&mut self, method: &str, path: &str, now: Instant) -> Result<(), Error> {
        if method == "GET" {
            return Ok(());
        }
        if let Some(until) = self.opening_until {
            if until > now {
                if method == "POST" && path == OPEN_DM {
                    return Err(Error::OpeningDmsTooFast {
                        retry_after_ms: (until - now).as_millis().min(u128::from(u64::MAX)) as u64,
                    });
                }
            } else {
                self.opening_until = None;
            }
        }
        if message_channel(method, path).is_some_and(|channel| self.unreachable.contains(&channel))
        {
            return Err(Error::NotMessageable);
        }
        Ok(())
    }

    /// Records a rejected write and returns the error to report for it.
    ///
    /// Reads are never held: a `50007` on a read says nothing about a write, and
    /// a `40003` cannot come from one.
    pub fn rejected(
        &mut self,
        method: &str,
        path: &str,
        code: Option<i64>,
        retry_after_ms: Option<u64>,
        now: Instant,
    ) -> Option<Error> {
        if method == "GET" {
            return None;
        }
        let restriction = Restriction::from_code(code, retry_after_ms)?;
        match restriction {
            Restriction::OpeningTooFast { retry_after_ms } => {
                self.opening_until = Some(now + Duration::from_millis(retry_after_ms));
            }
            Restriction::NotMessageable => {
                if let Some(channel) = message_channel(method, path)
                    && !self.unreachable.contains(&channel)
                {
                    if self.unreachable.len() == MAX_UNREACHABLE {
                        self.unreachable.pop_front();
                    }
                    self.unreachable.push_back(channel);
                }
            }
        }
        Some(restriction.error())
    }

    /// Forgets every hold.
    pub fn clear(&mut self) {
        self.opening_until = None;
        self.unreachable.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[test]
    fn only_the_documented_codes_are_restrictions() {
        assert_eq!(
            Restriction::from_code(Some(OPENING_TOO_FAST), Some(120_000)),
            Some(Restriction::OpeningTooFast {
                retry_after_ms: 120_000
            })
        );
        assert_eq!(
            Restriction::from_code(Some(NOT_MESSAGEABLE), None),
            Some(Restriction::NotMessageable)
        );
        for code in [None, Some(0), Some(40002), Some(40004), Some(50001)] {
            assert_eq!(Restriction::from_code(code, Some(1_000)), None);
        }
    }

    #[test]
    fn a_missing_or_absurd_delay_is_clamped() {
        let hold = |ms| match Restriction::from_code(Some(OPENING_TOO_FAST), ms) {
            Some(Restriction::OpeningTooFast { retry_after_ms }) => retry_after_ms,
            other => panic!("expected a hold, got {other:?}"),
        };
        assert_eq!(hold(None), OPENING_HOLD.as_millis() as u64);
        assert_eq!(hold(Some(0)), OPENING_HOLD.as_millis() as u64);
        assert_eq!(hold(Some(5_000)), 5_000);
        assert_eq!(hold(Some(u64::MAX)), MAX_OPENING_HOLD.as_millis() as u64);
    }

    #[test]
    fn only_a_message_create_names_a_conversation() {
        assert_eq!(message_channel("POST", "/channels/42/messages"), Some(42));
        assert_eq!(
            message_channel("POST", "/channels/42/messages?limit=1"),
            Some(42)
        );
        assert_eq!(message_channel("GET", "/channels/42/messages"), None);
        assert_eq!(message_channel("POST", "/channels/42/messages/7"), None);
        assert_eq!(message_channel("POST", "/channels/abc/messages"), None);
        assert_eq!(message_channel("POST", "/channels/42/typing"), None);
    }

    #[test]
    fn a_hold_refuses_the_next_open_without_a_request() {
        let now = Instant::now();
        let mut restrictions = Restrictions::default();
        assert!(restrictions.check("POST", OPEN_DM, now).is_ok());
        let error = restrictions
            .rejected("POST", OPEN_DM, Some(OPENING_TOO_FAST), Some(120_000), now)
            .expect("a documented code is a restriction");
        assert!(matches!(
            error,
            Error::OpeningDmsTooFast {
                retry_after_ms: 120_000
            }
        ));
        assert!(matches!(
            restrictions.check("POST", OPEN_DM, now + Duration::from_secs(1)),
            Err(Error::OpeningDmsTooFast {
                retry_after_ms: 119_000
            })
        ));
        // Reads and other writes are untouched.
        assert!(restrictions.check("GET", OPEN_DM, now).is_ok());
        assert!(
            restrictions
                .check("POST", "/channels/42/messages", now)
                .is_ok()
        );
        // The hold expires on its own.
        assert!(
            restrictions
                .check("POST", OPEN_DM, now + Duration::from_secs(121))
                .is_ok()
        );
    }

    #[test]
    fn an_unreachable_conversation_is_refused_and_others_are_not() {
        let now = Instant::now();
        let mut restrictions = Restrictions::default();
        assert!(matches!(
            restrictions.rejected(
                "POST",
                "/channels/5/messages",
                Some(NOT_MESSAGEABLE),
                None,
                now
            ),
            Some(Error::NotMessageable)
        ));
        assert!(matches!(
            restrictions.check("POST", "/channels/5/messages", now),
            Err(Error::NotMessageable)
        ));
        assert!(
            restrictions
                .check("POST", "/channels/6/messages", now)
                .is_ok()
        );
        // A read of the same conversation still goes out.
        assert!(
            restrictions
                .check("GET", "/channels/5/messages", now)
                .is_ok()
        );
        restrictions.clear();
        assert!(
            restrictions
                .check("POST", "/channels/5/messages", now)
                .is_ok()
        );
    }

    #[test]
    fn the_unreachable_list_is_bounded() {
        let now = Instant::now();
        let mut restrictions = Restrictions::default();
        for channel in 0..=MAX_UNREACHABLE as u64 {
            restrictions.rejected(
                "POST",
                &format!("/channels/{channel}/messages"),
                Some(NOT_MESSAGEABLE),
                None,
                now,
            );
        }
        assert_eq!(restrictions.unreachable.len(), MAX_UNREACHABLE);
        // The oldest was dropped, the newest kept.
        assert!(
            restrictions
                .check("POST", "/channels/0/messages", now)
                .is_ok()
        );
        assert!(matches!(
            restrictions.check(
                "POST",
                &format!("/channels/{MAX_UNREACHABLE}/messages"),
                now
            ),
            Err(Error::NotMessageable)
        ));
    }

    #[test]
    fn a_read_is_never_held() {
        let now = Instant::now();
        let mut restrictions = Restrictions::default();
        assert!(
            restrictions
                .rejected(
                    "GET",
                    "/channels/5/messages",
                    Some(NOT_MESSAGEABLE),
                    None,
                    now
                )
                .is_none()
        );
        assert!(
            restrictions
                .rejected("GET", OPEN_DM, Some(OPENING_TOO_FAST), None, now)
                .is_none()
        );
        assert!(
            restrictions
                .check("POST", "/channels/5/messages", now)
                .is_ok()
        );
        assert!(restrictions.check("POST", OPEN_DM, now).is_ok());
    }

    /// A message body the projection accepts.
    fn message(id: &str, channel: &str) -> serde_json::Value {
        json!({"id": id, "channel_id": channel, "author": {"id": "2"},
               "timestamp": "2026-01-01T00:00:00Z", "content": "hello"})
    }

    #[tokio::test]
    async fn opening_a_dm_too_fast_is_reported_and_then_held_locally() {
        let (client, fake) = client(vec![response(
            403,
            json!({"message": "You are opening direct messages too fast", "code": 40003,
                   "retry_after": 120.0}),
            &[],
        )]);
        let first = client.open_dm(1, 7).await;
        assert!(
            matches!(
                first,
                Err(Error::OpeningDmsTooFast {
                    retry_after_ms: 120_000
                })
            ),
            "got {first:?}"
        );
        // The second attempt never reaches the transport, and reports what is left.
        let second = client.open_dm(1, 7).await;
        match second {
            Err(Error::OpeningDmsTooFast { retry_after_ms }) => {
                assert!(
                    (119_000..=120_000).contains(&retry_after_ms),
                    "{retry_after_ms}"
                );
            }
            other => panic!("expected a hold, got {other:?}"),
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_refused_recipient_is_reported_and_then_held_locally() {
        let (client, fake) = client(vec![
            response(
                403,
                json!({"message": "Cannot send messages", "code": 50007}),
                &[],
            ),
            response(200, message("9", "6"), &[]),
        ]);
        assert!(matches!(
            client
                .send_message(5, "hello".into(), "n".into(), None, false, false)
                .await,
            Err(Error::NotMessageable)
        ));
        assert!(matches!(
            client
                .send_message(5, "hello".into(), "n".into(), None, false, false)
                .await,
            Err(Error::NotMessageable)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
        // Another conversation still sends.
        assert!(
            client
                .send_message(6, "hello".into(), "n".into(), None, false, false)
                .await
                .is_ok()
        );
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn an_undocumented_code_stays_a_generic_rejection() {
        let (client, fake) = client(vec![
            response(
                403,
                json!({"message": "Missing Access", "code": 50001}),
                &[],
            ),
            response(200, message("9", "5"), &[]),
        ]);
        assert!(matches!(
            client
                .send_message(5, "hello".into(), "n".into(), None, false, false)
                .await,
            Err(Error::Http { status: 403, .. })
        ));
        // Nothing was held, so the next send goes out.
        assert!(
            client
                .send_message(5, "hello".into(), "n".into(), None, false, false)
                .await
                .is_ok()
        );
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
}
