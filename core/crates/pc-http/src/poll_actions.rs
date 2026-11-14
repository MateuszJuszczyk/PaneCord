//! Single-attempt user-session poll mutations.
use crate::{Error, HttpClient};
#[derive(Debug, thiserror::Error)]
pub enum PollError {
    #[error("Invalid poll input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}
impl HttpClient {
    pub async fn create_poll(
        &self,
        channel: u64,
        question: String,
        answers: Vec<String>,
        duration: u32,
        multiselect: bool,
    ) -> Result<pc_model::Message, PollError> {
        if channel == 0
            || question.trim().is_empty()
            || question.chars().count() > 300
            || !(2..=10).contains(&answers.len())
            || answers
                .iter()
                .any(|a| a.trim().is_empty() || a.chars().count() > 55)
            || !(1..=768).contains(&duration)
        {
            return Err(PollError::InvalidInput);
        }
        let answers: Vec<_> = answers
            .into_iter()
            .map(|a| serde_json::json!({"poll_media":{"text":a}}))
            .collect();
        let body = serde_json::json!({"poll":{"question":{"text":question},"answers":answers,"duration":duration,"allow_multiselect":multiselect,"layout_type":1}});
        Ok(self
            .request_once(
                "POST",
                format!("/channels/{channel}/messages"),
                Some(body.to_string().into_bytes()),
            )
            .await?)
    }
    pub async fn vote_poll(
        &self,
        channel: u64,
        message: u64,
        answer_ids: Vec<u64>,
    ) -> Result<(), PollError> {
        if channel == 0 || message == 0 || answer_ids.len() > 10 || answer_ids.contains(&0) || {
            let mut ids = answer_ids.clone();
            ids.sort_unstable();
            ids.dedup();
            ids.len() != answer_ids.len()
        } {
            return Err(PollError::InvalidInput);
        }
        let _: serde_json::Value = self
            .request_once(
                "PUT",
                format!("/channels/{channel}/polls/{message}/answers/@me"),
                Some(
                    serde_json::json!({"answer_ids":answer_ids})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        Ok(())
    }
    pub async fn end_poll(
        &self,
        channel: u64,
        message: u64,
    ) -> Result<pc_model::Message, PollError> {
        if channel == 0 || message == 0 {
            return Err(PollError::InvalidInput);
        }
        Ok(self
            .request_once(
                "POST",
                format!("/channels/{channel}/polls/{message}/expire"),
                None,
            )
            .await?)
    }
}

#[cfg(test)]
mod tests {
    use crate::tests::{client, response};
    use serde_json::json;
    #[tokio::test]
    async fn user_poll_routes_and_single_attempts() {
        let message = json!({"id":"7","channel_id":"1","author":{"id":"2","username":"a"},"content":"","timestamp":"2024-01-01T00:00:00Z"});
        let (http, fake) = client(vec![
            response(200, message.clone(), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(200, message, &[]),
            response(429, json!({"retry_after":0}), &[]),
        ]);
        http.create_poll(1, "Question".into(), vec!["A".into(), "B".into()], 24, true)
            .await
            .unwrap();
        http.vote_poll(1, 7, vec![1, 2]).await.unwrap();
        http.vote_poll(1, 7, vec![]).await.unwrap();
        http.end_poll(1, 7).await.unwrap();
        assert!(http.vote_poll(1, 7, vec![1]).await.is_err());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 5);
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/1/messages"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["poll"]["answers"][1]["poll_media"]["text"], "B");
        assert_eq!(body["poll"]["duration"], 24);
        assert_eq!(requests[1].1.method, "PUT");
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/channels/1/polls/7/answers/@me"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"answer_ids":[1,2]})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[2].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"answer_ids":[]})
        );
        assert_eq!(
            requests[3].1.url,
            "https://discord.com/api/v9/channels/1/polls/7/expire"
        );
    }
    #[tokio::test]
    async fn invalid_input_never_reaches_transport() {
        let (http, fake) = client(vec![]);
        assert!(
            http.create_poll(1, "".into(), vec!["A".into(), "B".into()], 24, false)
                .await
                .is_err()
        );
        assert!(http.vote_poll(1, 2, vec![1, 1]).await.is_err());
        assert!(http.end_poll(0, 2).await.is_err());
        assert!(fake.requests.lock().unwrap().is_empty());
    }
}
