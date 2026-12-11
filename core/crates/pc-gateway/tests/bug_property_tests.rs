use pc_gateway::{Event, StreamTarget, run_with_liveness};
use pc_transport::{HttpHeader, TransportError, WsConn, WsConnector, WsFrame};
use serde_json::{Value, json};
use std::{
    collections::HashSet,
    num::NonZeroU64,
    sync::{Arc, Mutex},
};
use tokio::{
    sync::{mpsc, watch},
    time::{Duration, timeout},
};

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
}

struct FakeConn {
    incoming: tokio::sync::Mutex<mpsc::Receiver<Result<WsFrame, TransportError>>>,
    outgoing: mpsc::Sender<Value>,
}

#[async_trait::async_trait]
impl WsConn for FakeConn {
    async fn receive(&self) -> Result<WsFrame, TransportError> {
        self.incoming
            .lock()
            .await
            .recv()
            .await
            .unwrap_or(Err(TransportError::Cancelled))
    }

    async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
        let WsFrame::Text(text) = frame else {
            panic!("expected JSON frame");
        };
        let value: Value = serde_json::from_str(&text).expect("valid JSON");
        self.outgoing
            .send(value)
            .await
            .map_err(|_| TransportError::Cancelled)
    }

    fn close(&self, _code: u16, _reason: &str) {}
}

struct RecordingConnector {
    urls: Mutex<Vec<String>>,
    connections: Mutex<Vec<Arc<FakeConn>>>,
}

impl RecordingConnector {
    fn new(connections: Vec<Arc<FakeConn>>) -> Self {
        Self {
            urls: Mutex::new(Vec::new()),
            connections: Mutex::new(connections),
        }
    }

    fn urls(&self) -> Vec<String> {
        self.urls.lock().unwrap().clone()
    }
}

#[async_trait::async_trait]
impl WsConnector for RecordingConnector {
    async fn connect(
        &self,
        url: &str,
        _headers: &[HttpHeader],
        _max_message_bytes: u32,
    ) -> Result<Arc<dyn WsConn>, TransportError> {
        self.urls.lock().unwrap().push(url.to_owned());
        let mut conns = self.connections.lock().unwrap();
        if conns.is_empty() {
            return Err(TransportError::Cancelled);
        }
        Ok(conns.remove(0))
    }
}

fn pair() -> (
    Arc<FakeConn>,
    mpsc::Sender<Result<WsFrame, TransportError>>,
    mpsc::Receiver<Value>,
) {
    let (in_tx, in_rx) = mpsc::channel(32);
    let (out_tx, out_rx) = mpsc::channel(32);
    (
        Arc::new(FakeConn {
            incoming: tokio::sync::Mutex::new(in_rx),
            outgoing: out_tx,
        }),
        in_tx,
        out_rx,
    )
}

async fn send_json(tx: &mpsc::Sender<Result<WsFrame, TransportError>>, value: Value) {
    tx.send(Ok(WsFrame::Text(value.to_string()))).await.unwrap();
}

/// Property: `StreamTarget::key` is injective across guild vs DM calls and distinct IDs.
#[test]
fn prop_stream_target_key_injective() {
    let mut rng = Rng(0x57EA_3001);
    let mut seen = HashSet::new();
    let mut targets = HashSet::new();
    for _ in 0..1_000 {
        let guild = if rng.next().is_multiple_of(2) {
            Some(NonZeroU64::new((rng.next() % 50) + 1).unwrap())
        } else {
            None
        };
        let channel = NonZeroU64::new((rng.next() % 50) + 1).unwrap();
        let owner = NonZeroU64::new((rng.next() % 50) + 1).unwrap();
        let target = StreamTarget {
            guild,
            channel,
            owner,
        };
        let key = target.key();
        if guild.is_some() {
            assert!(key.starts_with("guild:"));
        } else {
            assert!(key.starts_with("call:"));
        }
        let inserted_target = targets.insert((guild, channel, owner));
        let inserted_key = seen.insert(key);
        assert_eq!(inserted_target, inserted_key);
    }
}

/// Bug history `306af45c` & `3c820db5`:
/// Holding `ProjectionReady` ack after READY must NOT block gateway control frames
/// (liveness wake probe op 1 and ACK op 11), and a valid `resume_gateway_url` is used on op 7.
#[tokio::test(start_paused = true)]
async fn prop_gateway_ready_backpressure_and_liveness_probe() {
    let (conn1, in1, mut out1) = pair();
    let (conn2, in2, mut out2) = pair();
    let connector = Arc::new(RecordingConnector::new(vec![conn1, conn2]));
    let (events_tx, mut events_rx) = mpsc::channel(32);
    let (stop_tx, stop_rx) = watch::channel(false);
    let (_sel_tx, sel_rx) = watch::channel(None);
    let (wake_tx, wake_rx) = watch::channel(0u64);

    let task = tokio::spawn(run_with_liveness(
        connector.clone(),
        "token".into(),
        json!({"os":"macos"}),
        events_tx,
        stop_rx,
        sel_rx,
        wake_rx,
    ));

    // HELLO -> IDENTIFY
    send_json(&in1, json!({"op": 10, "d": {"heartbeat_interval": 60_000}})).await;
    let identify = timeout(Duration::from_secs(5), out1.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(identify["op"], 2);

    // READY with a valid resume_gateway_url
    send_json(
        &in1,
        json!({
            "op": 0,
            "s": 1,
            "t": "READY",
            "d": {
                "session_id": "sess-1",
                "resume_gateway_url": "wss://gateway-us-east1-b.discord.gg"
            }
        }),
    )
    .await;

    // Drain until ProjectionReady and intentionally DO NOT ack it yet (commit 306af45c).
    let mut projection_ack = None;
    for _ in 0..4 {
        match timeout(Duration::from_secs(5), events_rx.recv())
            .await
            .unwrap()
            .unwrap()
        {
            Event::ProjectionReady(ack) => {
                projection_ack = Some(ack);
                break;
            }
            _ => continue,
        }
    }
    let projection_ack = projection_ack.expect("must emit ProjectionReady");

    // Trigger liveness wake (commit 3c820db5) while projection is still in flight.
    wake_tx.send(1).unwrap();
    let probe_beat = timeout(Duration::from_secs(5), out1.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        probe_beat["op"], 40,
        "wake probe must send its beat even while ProjectionReady is pending"
    );
    // ACK the probe, then release projection.
    send_json(&in1, json!({"op": 11, "d": null})).await;
    let _ = projection_ack.send(Ok(()));

    // Ask gateway to reconnect (op 7): it should dial the validated resume host and send RESUME (op 6).
    send_json(&in1, json!({"op": 7, "d": null})).await;
    send_json(&in2, json!({"op": 10, "d": {"heartbeat_interval": 60_000}})).await;
    let resume_frame = timeout(Duration::from_secs(30), out2.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(resume_frame["op"], 6);

    let urls = connector.urls();
    assert_eq!(urls.len(), 2);
    assert_eq!(
        urls[1],
        "wss://gateway-us-east1-b.discord.gg/?v=9&encoding=json&compress=zstd-stream"
    );

    stop_tx.send(true).unwrap();
    drop(in1);
    drop(in2);
    let _ = timeout(Duration::from_secs(5), task).await;
}

/// Property: spoofed `resume_gateway_url` hosts (non-`discord.gg`, non-`wss`, userinfo, port)
/// are rejected at READY and never dialled on reconnect.
#[tokio::test(start_paused = true)]
async fn prop_gateway_spoofed_resume_url_rejected_and_never_dialled() {
    let spoofed_urls = [
        "wss://evil.example/gateway",
        "ws://gateway.discord.gg/",
        "wss://user@gateway.discord.gg/",
        "wss://gateway.discord.gg:8443/",
        "wss://notdiscord.gg/",
    ];

    for bad_resume in spoofed_urls {
        let (conn1, in1, mut out1) = pair();
        let (conn2, in2, mut out2) = pair();
        let connector = Arc::new(RecordingConnector::new(vec![conn1, conn2]));
        let (events_tx, mut events_rx) = mpsc::channel(32);
        let (stop_tx, stop_rx) = watch::channel(false);
        let (_sel_tx, sel_rx) = watch::channel(None);
        let (_wake_tx, wake_rx) = watch::channel(0u64);

        let task = tokio::spawn(run_with_liveness(
            connector.clone(),
            "token".into(),
            json!({"os":"macos"}),
            events_tx,
            stop_rx,
            sel_rx,
            wake_rx,
        ));

        send_json(&in1, json!({"op": 10, "d": {"heartbeat_interval": 60_000}})).await;
        let identify = timeout(Duration::from_secs(5), out1.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(identify["op"], 2);

        // READY with a spoofed resume_gateway_url must be rejected immediately.
        send_json(
            &in1,
            json!({
                "op": 0,
                "s": 1,
                "t": "READY",
                "d": {
                    "session_id": "sess-1",
                    "resume_gateway_url": bad_resume
                }
            }),
        )
        .await;

        // Second connection receives HELLO and identifies cleanly on the official gateway URL.
        send_json(&in2, json!({"op": 10, "d": {"heartbeat_interval": 60_000}})).await;
        let second = timeout(Duration::from_secs(30), out2.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(second["op"], 2);

        while let Ok(ev) = events_rx.try_recv() {
            assert!(
                !matches!(ev, Event::Ready),
                "spoofed READY {bad_resume} must not emit Event::Ready"
            );
        }

        let urls = connector.urls();
        assert_eq!(urls.len(), 2);
        assert!(
            urls.iter()
                .all(|u| u.starts_with("wss://gateway.discord.gg/")),
            "spoofed resume URL {bad_resume} must never be dialled; got {urls:?}"
        );

        stop_tx.send(true).unwrap();
        drop(in1);
        drop(in2);
        let _ = timeout(Duration::from_secs(5), task).await;
    }
}
