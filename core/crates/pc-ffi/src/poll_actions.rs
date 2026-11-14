//! User-session poll actions.
use super::*;
fn poll_error(error: pc_http::poll_actions::PollError, changes: &pc_store::ChangeHub) -> CoreError {
    match error {
        pc_http::poll_actions::PollError::InvalidInput => CoreError::InvalidState {
            message: "Invalid poll input".into(),
        },
        pc_http::poll_actions::PollError::Http(error) => rest_error(error, changes),
    }
}
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn create_poll(
        &self,
        channel: u64,
        question: String,
        answers: Vec<String>,
        duration: u32,
        multiselect: bool,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .create_poll(channel, question, answers, duration, multiselect)
                .await
                .map_err(|e| poll_error(e, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn vote_poll(
        &self,
        channel: u64,
        message: u64,
        answer_ids: Vec<u64>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.vote_poll(channel, message, answer_ids)
                .await
                .map_err(|e| poll_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn end_poll(&self, channel: u64, message: u64) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .end_poll(channel, message)
                .await
                .map_err(|e| poll_error(e, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}
