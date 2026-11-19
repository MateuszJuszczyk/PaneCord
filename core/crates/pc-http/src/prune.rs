//! Guild member pruning. See docs/guild-prune.md.
use crate::{Error, HttpClient};

#[derive(Debug, thiserror::Error)]
pub enum PruneError {
    #[error("invalid prune input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

/// Discord accepts 1 to 30 days of inactivity.
pub const MIN_PRUNE_DAYS: u16 = 1;
pub const MAX_PRUNE_DAYS: u16 = 30;

fn valid(days: u16, roles: &[u64]) -> bool {
    (MIN_PRUNE_DAYS..=MAX_PRUNE_DAYS).contains(&days)
        && !roles.contains(&0)
        && !roles
            .iter()
            .enumerate()
            .any(|(i, role)| roles[..i].contains(role))
}

fn roles_param(roles: &[u64]) -> String {
    roles
        .iter()
        .map(u64::to_string)
        .collect::<Vec<_>>()
        .join(",")
}

impl HttpClient {
    /// Counts the members a prune would remove without removing anyone. Discord omits
    /// `pruned` when the count was not computed, which reads as zero here.
    pub async fn prune_count(
        &self,
        guild: u64,
        days: u16,
        roles: &[u64],
    ) -> Result<u64, PruneError> {
        if guild == 0 || !valid(days, roles) {
            return Err(PruneError::InvalidInput);
        }
        let mut path = format!("/guilds/{guild}/prune?days={days}");
        if !roles.is_empty() {
            path.push_str("&include_roles=");
            path.push_str(&roles_param(roles));
        }
        let body: serde_json::Value = self.request("GET", path, None).await?;
        Ok(body
            .get("pruned")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0))
    }

    /// Removes the inactive members. `compute_count` asks Discord to report how many
    /// were removed; without it the response carries no count.
    pub async fn begin_prune(
        &self,
        guild: u64,
        days: u16,
        compute_count: bool,
        roles: &[u64],
    ) -> Result<Option<u64>, PruneError> {
        if guild == 0 || !valid(days, roles) {
            return Err(PruneError::InvalidInput);
        }
        let mut body = serde_json::json!({
            "days": days,
            "compute_prune_count": compute_count,
        });
        if !roles.is_empty() {
            body["include_roles"] = roles.iter().map(u64::to_string).collect::<Vec<_>>().into();
        }
        let response: serde_json::Value = self
            .request_once(
                "POST",
                format!("/guilds/{guild}/prune"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(response.get("pruned").and_then(serde_json::Value::as_u64))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn counts_and_prunes_with_the_expected_wire_contract() {
        let (c, f) = client(vec![
            response(200, json!({"pruned":12}), &[]),
            response(200, json!({"pruned":3}), &[]),
            response(200, json!({}), &[]),
        ]);
        assert_eq!(c.prune_count(5, 7, &[]).await.unwrap(), 12);
        assert_eq!(c.begin_prune(5, 7, true, &[9, 10]).await.unwrap(), Some(3));
        assert_eq!(c.begin_prune(5, 7, false, &[]).await.unwrap(), None);
        let requests = f.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/prune?days=7"
        );
        assert_eq!(requests[1].1.method, "POST");
        let body = |i: usize| {
            serde_json::from_slice::<serde_json::Value>(requests[i].1.body.as_ref().unwrap())
                .unwrap()
        };
        assert_eq!(
            body(1),
            json!({"days":7,"compute_prune_count":true,"include_roles":["9","10"]})
        );
        assert_eq!(body(2), json!({"days":7,"compute_prune_count":false}));
    }

    #[tokio::test]
    async fn the_count_query_carries_the_roles() {
        let (c, f) = client(vec![response(200, json!({"pruned":0}), &[])]);
        c.prune_count(5, 30, &[9, 10]).await.unwrap();
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/prune?days=30&include_roles=9,10"
        );
    }

    #[tokio::test]
    async fn rejects_out_of_range_input_before_the_transport() {
        let (c, f) = client(vec![]);
        for days in [0, 31, u16::MAX] {
            assert!(matches!(
                c.prune_count(5, days, &[]).await,
                Err(PruneError::InvalidInput)
            ));
            assert!(matches!(
                c.begin_prune(5, days, true, &[]).await,
                Err(PruneError::InvalidInput)
            ));
        }
        assert!(matches!(
            c.prune_count(0, 7, &[]).await,
            Err(PruneError::InvalidInput)
        ));
        assert!(matches!(
            c.begin_prune(5, 7, true, &[0]).await,
            Err(PruneError::InvalidInput)
        ));
        assert!(matches!(
            c.begin_prune(5, 7, true, &[9, 9]).await,
            Err(PruneError::InvalidInput)
        ));
        assert!(f.requests.lock().unwrap().is_empty());
    }
}
