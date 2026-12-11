//! A bounded, in-memory diagnostic ring for one client session (plan section 0).
//!
//! Entries carry only enum-like facts: a relative timestamp, a phase, an attempt
//! counter, a transport kind, an HTTP status, a close-outcome category, a queue
//! length and a result word. There are deliberately no fields for account, channel
//! or session identifiers, URLs, raw server errors, headers, tokens, cookies, QR
//! payloads, SDP or message/media content — anything recorded here is safe to export.
//! The buffer lives only in memory (newest 200 entries) and is handed out solely
//! through `PaneClient::take_session_diagnostics`, on demand.

use std::{
    collections::VecDeque,
    sync::{Arc, Mutex},
    time::Instant,
};

use pc_model::locks::LockRecover;

pub const MAX_EVENTS: usize = 200;

/// One diagnostic entry. `phase`/`transport`/`close`/`outcome` are `&'static str`
/// category words chosen by the caller, never formatted server text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiagEvent {
    pub rel_ms: u64,
    pub phase: &'static str,
    pub attempt: Option<u8>,
    pub transport: &'static str,
    pub status: Option<u16>,
    pub close: &'static str,
    pub queue_len: usize,
    pub outcome: &'static str,
}

pub struct Diagnostics {
    started: Instant,
    transport: &'static str,
    events: Mutex<VecDeque<DiagEvent>>,
}

impl Diagnostics {
    #[cfg(test)]
    pub fn new() -> Arc<Self> {
        Self::for_transport("fixture")
    }

    pub fn for_transport(transport: &'static str) -> Arc<Self> {
        Arc::new(Self {
            started: Instant::now(),
            transport,
            events: Mutex::new(VecDeque::new()),
        })
    }

    pub fn record(&self, phase: &'static str, outcome: &'static str) {
        self.record_event(DiagEvent {
            rel_ms: 0,
            phase,
            attempt: None,
            transport: "",
            status: None,
            close: "",
            queue_len: 0,
            outcome,
        });
    }

    pub fn record_event(&self, mut event: DiagEvent) {
        event.rel_ms = self.started.elapsed().as_millis().min(u64::MAX as u128) as u64;
        if event.transport.is_empty() {
            event.transport = self.transport;
        }
        let mut events = self.events.lock_recover();
        events.push_back(event);
        while events.len() > MAX_EVENTS {
            events.pop_front();
        }
    }

    /// Drains the buffer as a JSON array. Export is on demand only; nothing here is
    /// persisted or sent anywhere by the client itself.
    pub fn take(&self) -> String {
        let drained: Vec<DiagEvent> = {
            let mut events = self.events.lock_recover();
            events.drain(..).collect()
        };
        let values: Vec<serde_json::Value> = drained
            .iter()
            .map(|event| {
                serde_json::json!({
                    "rel_ms": event.rel_ms,
                    "phase": event.phase,
                    "attempt": event.attempt,
                    "transport": event.transport,
                    "status": event.status,
                    "close": event.close,
                    "queue_len": event.queue_len,
                    "outcome": event.outcome,
                })
            })
            .collect();
        serde_json::Value::Array(values).to_string()
    }

    #[cfg(test)]
    pub fn len(&self) -> usize {
        self.events.lock_recover().len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_buffer_is_bounded_and_evicts_oldest_first() {
        let diag = Diagnostics::new();
        for i in 0..(MAX_EVENTS + 25) {
            diag.record_event(DiagEvent {
                rel_ms: 0,
                phase: "gateway",
                attempt: Some((i % 250) as u8),
                transport: "chromium",
                status: Some(200),
                close: "invalid_session",
                queue_len: i,
                outcome: "stopped",
            });
        }
        assert_eq!(diag.len(), MAX_EVENTS);
        let exported: serde_json::Value = serde_json::from_str(&diag.take()).unwrap();
        let rows = exported.as_array().unwrap();
        assert_eq!(rows.len(), MAX_EVENTS);
        // The first surviving entry is the 26th recorded one.
        assert_eq!(rows[0]["queue_len"], 25);
        assert_eq!(rows[MAX_EVENTS - 1]["queue_len"], (MAX_EVENTS + 24) as u64);
        assert_eq!(diag.len(), 0);
    }

    #[test]
    fn plain_events_record_the_selected_transport() {
        let diag = Diagnostics::for_transport("external_fallback");
        diag.record("start", "started");
        let parsed: serde_json::Value = serde_json::from_str(&diag.take()).unwrap();
        assert_eq!(parsed[0]["transport"], "external_fallback");
    }

    #[test]
    fn an_export_carries_categories_only() {
        let diag = Diagnostics::new();
        diag.record_event(DiagEvent {
            rel_ms: 0,
            phase: "gateway",
            attempt: Some(2),
            transport: "urlsession",
            status: Some(429),
            close: "rate_limited",
            queue_len: 3,
            outcome: "stopped",
        });
        let exported = diag.take();
        for forbidden in [
            "token",
            "authorization",
            "cookie",
            "http://",
            "https://",
            "session_id",
            "user_id",
            "channel",
        ] {
            assert!(
                !exported.contains(forbidden),
                "{forbidden} leaked into {exported}"
            );
        }
        let parsed: serde_json::Value = serde_json::from_str(&exported).unwrap();
        assert_eq!(parsed[0]["close"], "rate_limited");
        assert_eq!(parsed[0]["attempt"], 2);
    }
}
