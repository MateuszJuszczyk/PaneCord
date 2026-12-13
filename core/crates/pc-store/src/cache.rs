//! Bounded per-channel message cache. It lets partial gateway updates (MESSAGE_UPDATE with
//! only `embeds`, reaction events) be merged into the full message before the UI sees it.
use crate::MessageOp;
use pc_model::{GatewayEvent, Message};
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

#[derive(Clone, Copy)]
pub struct SnapshotTicket {
    epoch: u64,
    channel: u64,
    incarnation: u64,
    mark: u64,
}
#[derive(Default)]
struct Mutations {
    incarnation: u64,
    marks: HashMap<u64, u64>,
    tombstones: VecDeque<u64>,
    tombstone_set: HashSet<u64>,
}
pub struct MessageCache {
    epoch: u64,
    mark: u64,
    mutations: HashMap<u64, Mutations>,
    channels: HashMap<u64, BTreeMap<u64, Message>>,
    /// Least recently used channel first.
    order: VecDeque<u64>,
    max_channels: usize,
    max_per_channel: usize,
}
impl Default for MessageCache {
    fn default() -> Self {
        Self::new(16, 1_500)
    }
}
impl MessageCache {
    pub fn new(max_channels: usize, max_per_channel: usize) -> Self {
        Self {
            epoch: 0,
            mark: 0,
            mutations: HashMap::new(),
            channels: HashMap::new(),
            order: VecDeque::new(),
            max_channels: max_channels.max(1),
            max_per_channel: max_per_channel.max(1),
        }
    }
    fn touch(&mut self, channel: u64) -> &mut BTreeMap<u64, Message> {
        if let Some(index) = self.order.iter().position(|c| *c == channel) {
            self.order.remove(index);
        }
        self.order.push_back(channel);
        while self.order.len() > self.max_channels {
            if let Some(old) = self.order.pop_front() {
                self.channels.remove(&old);
                self.mutations.remove(&old);
            }
        }
        if !self.mutations.contains_key(&channel) {
            self.mark += 1;
            self.mutations.insert(
                channel,
                Mutations {
                    incarnation: self.mark,
                    ..Default::default()
                },
            );
        }
        self.channels.entry(channel).or_default()
    }
    pub fn insert(&mut self, message: Message) {
        let channel = message.channel_id.0;
        let max = self.max_per_channel;
        self.touch(channel);
        let messages = self.channels.entry(channel).or_default();
        messages.insert(message.id.0, message);
        while messages.len() > max {
            if let Some((evicted_id, _)) = messages.pop_first()
                && let Some(meta) = self.mutations.get_mut(&channel)
                && !meta.tombstone_set.contains(&evicted_id)
            {
                meta.marks.remove(&evicted_id);
            }
        }
    }
    pub fn get(&self, channel: u64, id: u64) -> Option<&Message> {
        self.channels.get(&channel)?.get(&id)
    }
    pub fn len(&self, channel: u64) -> usize {
        self.channels.get(&channel).map_or(0, BTreeMap::len)
    }
    pub fn is_empty(&self) -> bool {
        self.channels.values().all(BTreeMap::is_empty)
    }
    pub fn forget_channel(&mut self, channel: u64) {
        self.mutations.remove(&channel);
        self.channels.remove(&channel);
        self.order.retain(|c| *c != channel);
    }
    pub fn reset(&mut self) {
        self.epoch += 1;
        self.channels.clear();
        self.mutations.clear();
        self.order.clear();
    }
    pub fn begin_snapshot(&mut self, channel: u64) -> SnapshotTicket {
        self.touch(channel);
        SnapshotTicket {
            epoch: self.epoch,
            channel,
            incarnation: self.mutations[&channel].incarnation,
            mark: self.mark,
        }
    }
    pub fn is_current(&self, ticket: SnapshotTicket) -> bool {
        ticket.epoch == self.epoch
            && self
                .mutations
                .get(&ticket.channel)
                .is_some_and(|m| m.incarnation == ticket.incarnation)
    }

    /// Missing channel metadata means eviction/close invalidated this request. Reject it
    /// rather than treating its old snapshot as authoritative after reopening.
    pub fn merge_snapshot(
        &mut self,
        ticket: SnapshotTicket,
        page: Vec<Message>,
        is_open: bool,
    ) -> Vec<Message> {
        if !self.is_current(ticket) {
            return vec![];
        }
        if is_open {
            self.touch(ticket.channel);
        }
        let max = self.max_per_channel;
        let mut merged = Vec::with_capacity(page.len());
        for mut message in page {
            let id = message.id.0;
            let mutations = &self.mutations[&ticket.channel];
            if mutations.tombstone_set.contains(&id) {
                continue;
            }
            if mutations
                .marks
                .get(&id)
                .is_some_and(|mark| *mark > ticket.mark)
            {
                if let Some(current) = self.get(ticket.channel, id) {
                    merged.push(current.clone());
                }
                continue;
            }
            if let (Some(current), Some(incoming)) = (
                self.get(ticket.channel, id).and_then(|m| m.poll.as_ref()),
                message.poll.as_mut(),
            ) && incoming.results.is_none()
            {
                incoming.results = current.results.clone();
            }
            if is_open {
                let messages = self.channels.entry(ticket.channel).or_default();
                messages.insert(id, message.clone());
                while messages.len() > max {
                    if let Some((evicted_id, _)) = messages.pop_first()
                        && let Some(meta) = self.mutations.get_mut(&ticket.channel)
                        && !meta.tombstone_set.contains(&evicted_id)
                    {
                        meta.marks.remove(&evicted_id);
                    }
                }
            }
            merged.push(message);
        }
        merged
    }
    fn record_mutation(&mut self, channel: u64, id: u64, deleted: bool) {
        self.touch(channel);
        self.mark += 1;
        let rows = &self.channels[&channel];
        let metadata = self.mutations.get_mut(&channel).unwrap();
        if deleted && metadata.tombstone_set.insert(id) {
            metadata.tombstones.push_back(id);
            if metadata.tombstones.len() > 1024
                && let Some(evicted_id) = metadata.tombstones.pop_front()
            {
                metadata.tombstone_set.remove(&evicted_id);
                if !rows.contains_key(&evicted_id) {
                    metadata.marks.remove(&evicted_id);
                }
            }
        }
        if rows.contains_key(&id) || metadata.tombstone_set.contains(&id) {
            metadata.marks.insert(id, self.mark);
        } else {
            metadata.marks.remove(&id);
        }
    }
    fn upsert(&self, channel: u64, id: u64) -> Vec<MessageOp> {
        self.get(channel, id)
            .map(|m| {
                vec![MessageOp::Upsert {
                    message: Box::new(m.clone()),
                }]
            })
            .unwrap_or_default()
    }
    fn modify(&mut self, channel: u64, id: u64, f: impl FnOnce(&mut Message)) -> Vec<MessageOp> {
        match self.channels.get_mut(&channel).and_then(|m| m.get_mut(&id)) {
            Some(message) => {
                f(message);
                self.record_mutation(channel, id, false);
                self.upsert(channel, id)
            }
            None => vec![],
        }
    }
    /// Applies a message event and returns the ops the UI needs. Partial updates and
    /// reactions for messages that are not cached produce no ops.
    pub fn apply(&mut self, event: GatewayEvent, self_id: Option<u64>) -> Vec<MessageOp> {
        match event {
            GatewayEvent::MessageCreate(message) => {
                let (channel, id) = (message.channel_id.0, message.id.0);
                self.insert(*message);
                self.record_mutation(channel, id, false);
                self.upsert(channel, id)
            }
            GatewayEvent::MessageUpdate(update) => {
                let (channel, id) = (update.channel_id.0, update.id.0);
                if self.get(channel, id).is_some() {
                    self.modify(channel, id, |m| m.apply_update(*update))
                } else if let Some(message) = update.into_message() {
                    self.insert(message);
                    self.record_mutation(channel, id, false);
                    self.upsert(channel, id)
                } else {
                    vec![]
                }
            }
            GatewayEvent::MessageDelete { id, channel_id, .. } => {
                if let Some(messages) = self.channels.get_mut(&channel_id.0) {
                    messages.remove(&id.0);
                }
                self.record_mutation(channel_id.0, id.0, true);
                vec![MessageOp::Remove { id: id.0 }]
            }
            GatewayEvent::MessageDeleteBulk { ids, channel_id } => ids
                .into_iter()
                .flat_map(|id| {
                    self.apply(
                        GatewayEvent::MessageDelete {
                            id,
                            channel_id,
                            guild_id: None,
                        },
                        self_id,
                    )
                })
                .collect(),

            // Vote dispatches do not carry an authoritative total. Invalidate rather than
            // incrementing a potentially duplicated or out-of-order event.
            GatewayEvent::PollVote {
                channel_id,
                message_id,
            } => self.modify(channel_id.0, message_id.0, |m| {
                if let Some(poll) = &mut m.poll {
                    poll.results = Some(None);
                }
            }),
            GatewayEvent::ReactionAdd(r) => {
                let me = r.user_id.map(|u| u.0) == self_id && self_id.is_some();
                let burst = r.is_burst();
                self.modify(r.channel_id.0, r.message_id.0, |m| {
                    m.add_reaction(&r.emoji, burst, me)
                })
            }
            GatewayEvent::ReactionRemove(r) => {
                let me = r.user_id.map(|u| u.0) == self_id && self_id.is_some();
                let burst = r.is_burst();
                self.modify(r.channel_id.0, r.message_id.0, |m| {
                    m.remove_reaction(&r.emoji, burst, me)
                })
            }
            GatewayEvent::ReactionRemoveAll {
                channel_id,
                message_id,
            } => self.modify(channel_id.0, message_id.0, |m| m.reactions.clear()),
            GatewayEvent::ReactionRemoveEmoji {
                channel_id,
                message_id,
                emoji,
            } => self.modify(channel_id.0, message_id.0, |m| {
                m.remove_reaction_emoji(&emoji)
            }),
            GatewayEvent::Unknown { .. } => vec![],
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn poll_vote_invalidates_counts_and_fences_old_snapshot() {
        let mut cache = MessageCache::default();
        let mut message = msg(10, 1);
        message.poll = Some(serde_json::from_value(json!({"question":{"text":"Pick"},"answers":[{"answer_id":7,"poll_media":{"text":"A"}}],"expiry":null,"allow_multiselect":false,"layout_type":1,"results":{"is_finalized":false,"answer_counts":[{"id":7,"count":4,"me_voted":false}]}})).unwrap());
        cache.insert(message.clone());
        let ticket = cache.begin_snapshot(1);
        for name in [
            "MESSAGE_POLL_VOTE_ADD",
            "MESSAGE_POLL_VOTE_ADD",
            "MESSAGE_POLL_VOTE_REMOVE",
        ] {
            let event = GatewayEvent::from_dispatch(
                name,
                json!({"channel_id":"1","message_id":"10","user_id":"5","answer_id":7}),
            )
            .unwrap();
            assert_eq!(event.channel_id().unwrap().0, 1);
            cache.apply(event, Some(5));
        }
        let merged = cache.merge_snapshot(ticket, vec![message], true);
        assert_eq!(merged[0].poll.as_ref().unwrap().results, Some(None));
    }
    fn msg(id: u64, channel: u64) -> Message {
        serde_json::from_value(json!({"id":id.to_string(),"channel_id":channel.to_string(),"author":{"id":"5","username":"a"},"content":"https://example.com","timestamp":"2026-11-09T10:00:00Z"})).unwrap()
    }
    fn event(t: &str, d: serde_json::Value) -> GatewayEvent {
        GatewayEvent::from_dispatch(t, d).unwrap()
    }
    #[test]
    fn poll_snapshots_preserve_unknown_results_and_fence_gateway_reset() {
        let mut cache = MessageCache::default();
        let poll = |count| json!({"question":{"text":"Pick"},"answers":[{"answer_id":7,"poll_media":{"text":"A"}}],"expiry":null,"allow_multiselect":false,"layout_type":1,"results":{"is_finalized":false,"answer_counts":[{"id":7,"count":count,"me_voted":false}]}});
        let mut message = msg(10, 1);
        message.poll = Some(serde_json::from_value(poll(4)).unwrap());
        cache.insert(message.clone());
        let ticket = cache.begin_snapshot(1);
        let mut omitted = message.clone();
        omitted.poll.as_mut().unwrap().results = None;
        let page = cache.merge_snapshot(ticket, vec![omitted], true);
        assert_eq!(page[0].poll, message.poll);
        let ticket = cache.begin_snapshot(1);
        cache.apply(
            event(
                "MESSAGE_UPDATE",
                json!({"id":"10","channel_id":"1","poll":poll(8)}),
            ),
            None,
        );
        let page = cache.merge_snapshot(ticket, vec![message.clone()], true);
        assert_eq!(
            page[0]
                .poll
                .as_ref()
                .unwrap()
                .results
                .as_ref()
                .unwrap()
                .as_ref()
                .unwrap()
                .answer_counts[0]
                .count,
            8
        );
        cache.apply(
            event(
                "MESSAGE_UPDATE",
                json!({"id":"10","channel_id":"1","content":"preserve poll"}),
            ),
            None,
        );
        assert!(cache.get(1, 10).unwrap().poll.is_some());
        cache.apply(
            event(
                "MESSAGE_UPDATE",
                json!({"id":"10","channel_id":"1","poll":null}),
            ),
            None,
        );
        assert!(cache.get(1, 10).unwrap().poll.is_none());
        let ticket = cache.begin_snapshot(1);
        cache.reset();
        assert!(cache.merge_snapshot(ticket, vec![message], true).is_empty());
        assert!(cache.is_empty());
    }

    #[test]
    fn partial_update_merges_embeds_into_cached_message() {
        let mut cache = MessageCache::default();
        let ops = cache.apply(
            event("MESSAGE_CREATE", serde_json::to_value(msg(10, 1)).unwrap()),
            Some(5),
        );
        assert_eq!(ops.len(), 1);
        let ops = cache.apply(
            event(
                "MESSAGE_UPDATE",
                json!({"id":"10","channel_id":"1","embeds":[{"type":"link","url":"https://example.com","title":"Example"}]}),
            ),
            Some(5),
        );
        let [MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!("expected one upsert")
        };
        assert_eq!(message.content, "https://example.com");
        assert_eq!(message.embeds[0].title.as_deref(), Some("Example"));
        // Partial update for an unknown message is dropped; a full one is inserted.
        assert!(
            cache
                .apply(
                    event(
                        "MESSAGE_UPDATE",
                        json!({"id":"11","channel_id":"1","embeds":[]})
                    ),
                    None
                )
                .is_empty()
        );
        assert_eq!(
            cache
                .apply(
                    event("MESSAGE_UPDATE", serde_json::to_value(msg(12, 1)).unwrap()),
                    None
                )
                .len(),
            1
        );
    }
    #[test]
    fn reactions_and_deletes() {
        let mut cache = MessageCache::default();
        cache.insert(msg(10, 1));
        let add = |user: &str| {
            event(
                "MESSAGE_REACTION_ADD",
                json!({"user_id":user,"channel_id":"1","message_id":"10","emoji":{"id":null,"name":"🔥"}}),
            )
        };
        cache.apply(add("5"), Some(5));
        let ops = cache.apply(add("6"), Some(5));
        let [MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!()
        };
        assert_eq!(message.reactions[0].count, 2);
        assert!(message.reactions[0].me);
        let ops = cache.apply(
            event(
                "MESSAGE_REACTION_REMOVE",
                json!({"user_id":"5","channel_id":"1","message_id":"10","emoji":{"name":"🔥"}}),
            ),
            Some(5),
        );
        let [MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!()
        };
        assert!(!message.reactions[0].me);
        assert_eq!(message.reactions[0].count, 1);
        let ops = cache.apply(
            event(
                "MESSAGE_REACTION_REMOVE_ALL",
                json!({"channel_id":"1","message_id":"10"}),
            ),
            Some(5),
        );
        let [MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!()
        };
        assert!(message.reactions.is_empty());
        assert_eq!(
            cache.apply(
                event("MESSAGE_DELETE", json!({"id":"10","channel_id":"1"})),
                None
            ),
            vec![MessageOp::Remove { id: 10 }]
        );
        assert!(cache.get(1, 10).is_none());
    }
    #[test]
    fn late_history_must_not_resurrect_delete_or_edit() {
        let mut cache = MessageCache::default();
        cache.insert(msg(10, 1));
        let ticket = cache.begin_snapshot(1);
        cache.apply(
            event("MESSAGE_DELETE", json!({"id":"10","channel_id":"1"})),
            None,
        );
        assert!(
            cache
                .merge_snapshot(ticket, vec![msg(10, 1)], true)
                .is_empty()
        );
        assert!(cache.get(1, 10).is_none());
    }
    #[test]
    fn snapshot_edit_reset_close_and_eviction() {
        let mut cache = MessageCache::new(1, 2);
        cache.insert(msg(10, 1));
        let ticket = cache.begin_snapshot(1);
        cache.apply(
            event(
                "MESSAGE_UPDATE",
                json!({"id":"10","channel_id":"1","content":"edited"}),
            ),
            None,
        );
        cache.apply(
            event(
                "MESSAGE_REACTION_ADD",
                json!({"user_id":"5","channel_id":"1","message_id":"10","emoji":{"name":"x"}}),
            ),
            Some(5),
        );
        let page = cache.merge_snapshot(ticket, vec![msg(10, 1)], true);
        assert_eq!(page[0].content, "edited");
        assert_eq!(page[0].reactions[0].count, 1);
        let ops = cache.apply(
            event(
                "MESSAGE_REACTION_REMOVE_ALL",
                json!({"channel_id":"1","message_id":"10"}),
            ),
            None,
        );
        let [MessageOp::Upsert { message }] = ops.as_slice() else {
            panic!()
        };
        assert_eq!(message.content, "edited");
        cache.forget_channel(1);
        assert!(
            cache
                .merge_snapshot(ticket, vec![msg(10, 1)], false)
                .is_empty()
        );
        assert!(cache.is_empty());
        cache.begin_snapshot(1);
        assert!(
            cache
                .merge_snapshot(ticket, vec![msg(10, 1)], true)
                .is_empty()
        );
        let ticket = cache.begin_snapshot(1);
        cache.reset();
        assert!(cache.is_empty());
        assert!(
            cache
                .merge_snapshot(ticket, vec![msg(10, 1)], true)
                .is_empty()
        );
        let ticket = cache.begin_snapshot(1);
        cache.insert(msg(20, 2));
        assert!(
            cache
                .merge_snapshot(ticket, vec![msg(10, 1)], true)
                .is_empty()
        );
    }
    #[test]
    fn metadata_is_bounded() {
        let mut cache = MessageCache::new(1, 2);
        for id in 1..=2000 {
            cache.apply(
                event(
                    "MESSAGE_DELETE",
                    json!({"id":id.to_string(),"channel_id":"1"}),
                ),
                None,
            );
        }
        assert_eq!(cache.mutations[&1].tombstones.len(), 1024);
        assert_eq!(cache.mutations[&1].marks.len(), 1024);
        cache.insert(msg(1, 2));
        assert!(!cache.mutations.contains_key(&1));
    }
    #[test]
    fn bounded() {
        let mut cache = MessageCache::new(2, 3);
        for id in 1..=5 {
            cache.insert(msg(id, 1));
        }
        assert_eq!(cache.len(1), 3);
        assert!(cache.get(1, 1).is_none());
        cache.insert(msg(1, 2));
        cache.insert(msg(1, 3));
        assert_eq!(cache.len(1), 0);
        assert!(!cache.is_empty());
    }
}
