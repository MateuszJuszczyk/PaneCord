//! One bounded REST worker refreshes authoritative poll results after vote invalidation.
use pc_model::locks::LockRecover;
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

pub(crate) struct PollRefresher {
    requests: tokio::sync::mpsc::Sender<(u64, u64, u64)>,
    task: tokio::task::JoinHandle<()>,
}
impl PollRefresher {
    pub(crate) fn new(
        rest: Arc<pc_http::HttpClient>,
        cache: Arc<Mutex<pc_store::MessageCache>>,
        open: Arc<Mutex<HashMap<u64, u64>>>,
        changes: Arc<pc_store::ChangeHub>,
    ) -> Self {
        let (requests, mut input) = tokio::sync::mpsc::channel::<(u64, u64, u64)>(32);
        let task = crate::rt().spawn(async move {
            while let Some((channel, message, incarnation)) = input.recv().await {
                let ticket = {
                    let open = open.lock_recover();
                    if open.get(&channel) != Some(&incarnation) {
                        continue;
                    }
                    cache.lock_recover().begin_snapshot(channel)
                };
                match rest.messages_around(channel, message, 1).await {
                    Ok(page) => {
                        let open = open.lock_recover();
                        if open.get(&channel) != Some(&incarnation) {
                            continue;
                        }
                        let page = page
                            .into_iter()
                            .filter(|m| m.channel_id.0 == channel && m.id.0 == message)
                            .collect();
                        let merged = cache.lock_recover().merge_snapshot(ticket, page, true);
                        if !merged.is_empty() {
                            changes.push(pc_store::Change::Messages {
                                channel,
                                ops: merged
                                    .into_iter()
                                    .map(|message| pc_store::MessageOp::Upsert {
                                        message: Box::new(message),
                                    })
                                    .collect(),
                            });
                        }
                    }
                    Err(pc_http::Error::AuthInvalid { .. }) => {
                        changes.push(pc_store::Change::AuthInvalid);
                    }
                    // Keep the invalidated/unknown state. No fabricated counts or mutation retry.
                    Err(_) => {}
                }
            }
        });
        Self { requests, task }
    }
    pub(crate) fn request(&self, channel: u64, message: u64, incarnation: u64) {
        // Floods remain bounded; a dropped refresh leaves unknown results until the next snapshot.
        let _ = self.requests.try_send((channel, message, incarnation));
    }
}
impl Drop for PollRefresher {
    fn drop(&mut self) {
        self.task.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::{Http, HttpRequest, HttpResponse, TransportError};
    use serde_json::json;
    use std::time::Duration;
    use tokio::sync::{mpsc, oneshot};

    type Request = (HttpRequest, oneshot::Sender<HttpResponse>);
    struct FakeHttp(mpsc::UnboundedSender<Request>);
    #[async_trait::async_trait]
    impl Http for FakeHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let (reply, result) = oneshot::channel();
            self.0
                .send((request, reply))
                .map_err(|_| TransportError::Cancelled)?;
            result.await.map_err(|_| TransportError::Cancelled)
        }
    }
    struct Fixture {
        worker: PollRefresher,
        requests: mpsc::UnboundedReceiver<Request>,
        cache: Arc<Mutex<pc_store::MessageCache>>,
        open: Arc<Mutex<HashMap<u64, u64>>>,
        hub: Arc<pc_store::ChangeHub>,
    }
    impl Fixture {
        fn new() -> Self {
            let (sender, requests) = mpsc::unbounded_channel();
            let rest = Arc::new(pc_http::HttpClient::new(
                Arc::new(FakeHttp(sender)),
                "test".into(),
            ));
            let cache = Arc::new(Mutex::new(pc_store::MessageCache::default()));
            cache.lock_recover().insert(message(4));
            let open = Arc::new(Mutex::new(HashMap::from([(1, 7)])));
            let hub = Arc::new(pc_store::ChangeHub::default());
            let worker = PollRefresher::new(rest, cache.clone(), open.clone(), hub.clone());
            Self {
                worker,
                requests,
                cache,
                open,
                hub,
            }
        }
        async fn next_request(&mut self) -> Request {
            tokio::time::timeout(Duration::from_secs(2), self.requests.recv())
                .await
                .unwrap()
                .unwrap()
        }
        fn cached_results(&self) -> Option<Option<pc_model::PollResults>> {
            self.cache
                .lock_recover()
                .get(1, 10)
                .unwrap()
                .poll
                .as_ref()
                .unwrap()
                .results
                .clone()
        }
    }
    fn message(count: u32) -> pc_model::Message {
        serde_json::from_value(json!({"id":"10","channel_id":"1","author":{"id":"5","username":"a"},"content":"","timestamp":"2026-11-09T10:00:00Z","poll":{"question":{"text":"Pick"},"answers":[{"answer_id":7,"poll_media":{"text":"A"}}],"expiry":null,"allow_multiselect":false,"layout_type":1,"results":{"is_finalized":false,"answer_counts":[{"id":7,"count":count,"me_voted":false}]}}})).unwrap()
    }
    fn response(count: u32) -> HttpResponse {
        HttpResponse {
            status: 200,
            headers: vec![],
            body: serde_json::to_vec(&vec![message(count)]).unwrap(),
        }
    }
    async fn next_change(hub: &pc_store::ChangeHub) -> pc_store::ChangeBatch {
        tokio::time::timeout(Duration::from_secs(2), hub.next())
            .await
            .unwrap()
            .unwrap()
    }
    fn upsert(batch: pc_store::ChangeBatch) -> pc_model::Message {
        let [pc_store::Change::Messages { channel: 1, ops }] = batch.changes.as_slice() else {
            panic!("unexpected batch: {batch:?}")
        };
        let [pc_store::MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!("unexpected ops: {ops:?}")
        };
        (**message).clone()
    }

    #[tokio::test]
    async fn refresh_merges_authoritative_results_and_emits_change() {
        let mut f = Fixture::new();
        f.worker.request(1, 10, 7);
        let (request, reply) = f.next_request().await;
        assert_eq!(request.method, "GET");
        assert!(
            request
                .url
                .contains("/channels/1/messages?limit=1&around=10")
        );
        reply.send(response(12)).unwrap();
        let updated = upsert(next_change(&f.hub).await);
        assert_eq!(
            updated
                .poll
                .unwrap()
                .results
                .unwrap()
                .unwrap()
                .answer_counts[0]
                .count,
            12
        );
        assert_eq!(
            f.cached_results().unwrap().unwrap().answer_counts[0].count,
            12
        );
    }

    #[tokio::test]
    async fn vote_during_fetch_fences_stale_results() {
        let mut f = Fixture::new();
        f.worker.request(1, 10, 7);
        let (_, reply) = f.next_request().await;
        let vote = pc_model::GatewayEvent::from_dispatch(
            "MESSAGE_POLL_VOTE_ADD",
            json!({"channel_id":"1","message_id":"10","user_id":"5","answer_id":7}),
        )
        .unwrap();
        f.cache.lock_recover().apply(vote, Some(5));
        reply.send(response(4)).unwrap();
        let updated = upsert(next_change(&f.hub).await);
        assert_eq!(updated.poll.unwrap().results, Some(None));
        assert_eq!(f.cached_results(), Some(None));
    }

    #[tokio::test]
    async fn close_and_reopen_fences_old_fetch() {
        let mut f = Fixture::new();
        f.worker.request(1, 10, 7);
        let (_, reply) = f.next_request().await;
        {
            let mut open = f.open.lock_recover();
            open.remove(&1);
            f.cache.lock_recover().forget_channel(1);
            open.insert(1, 8);
            f.cache.lock_recover().insert(message(22));
        }
        reply.send(response(4)).unwrap();
        f.worker.request(1, 10, 8);
        let (_, next_reply) = f.next_request().await; // prior result is processed before this request
        assert_eq!(
            f.cached_results().unwrap().unwrap().answer_counts[0].count,
            22
        );
        assert!(
            tokio::time::timeout(Duration::from_millis(50), f.hub.next())
                .await
                .is_err()
        );
        next_reply.send(response(23)).unwrap();
        let updated = upsert(next_change(&f.hub).await);
        assert_eq!(
            updated
                .poll
                .unwrap()
                .results
                .unwrap()
                .unwrap()
                .answer_counts[0]
                .count,
            23
        );
    }
}
