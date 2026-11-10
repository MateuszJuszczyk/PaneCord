//! Gateway session ownership, heartbeat supervision and bounded dispatch delivery.
use pc_model::GatewayPayload;
use pc_transport::{GatewaySender, GatewaySocket, TransportError, WsConnector, WsFrame};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};
use tokio::{
    sync::{mpsc, watch},
    time::{Duration, timeout},
};

const MAX_PAYLOAD: usize = 64 * 1024 * 1024;
const GATEWAY: &str = "wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream";

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Transport(#[from] TransportError),
    #[error("invalid gateway payload")]
    Protocol,
    #[error("gateway heartbeat not acknowledged")]
    Heartbeat,
    #[error("gateway requested reconnect")]
    Reconnect,
    #[error("gateway invalid session")]
    InvalidSession,
    #[error("gateway authentication rejected")]
    AuthInvalid,
    #[error("gateway session expired")]
    SessionExpired,
    #[error("gateway configuration rejected: {0}")]
    Configuration(u16),
    #[error("gateway cancelled")]
    Cancelled,
}
#[derive(Debug)]
pub enum Event {
    Connecting { resuming: bool },
    Ready,
    Dispatch(GatewayPayload),
    Disconnected,
    SessionInvalid,
    ProjectionReady(tokio::sync::oneshot::Sender<()>),
}
#[derive(Default)]
struct HeartbeatState {
    seq: Option<u64>,
    awaiting_ack: bool,
}
#[derive(Default)]
struct Resume {
    id: Option<String>,
    url: Option<String>,
    seq: Option<u64>,
}

/// One owner runs a session until cancellation or a terminal authentication/configuration error.
/// Tokens and full payloads are deliberately never logged.
pub async fn run(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    mut stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
) -> Result<(), Error> {
    let mut resume = Resume::default();
    let mut failures = 0u32;
    let mut subscription = Subscription {
        selection,
        sent: None,
    };
    loop {
        emit(
            &output,
            Event::Connecting {
                resuming: resume.id.is_some(),
            },
            &mut stop,
        )
        .await?;
        let connected_at = tokio::time::Instant::now();
        let mut connection_stop = stop.clone();
        let result = tokio::select! {
            biased;
            _ = cancelled(&mut stop) => return Ok(()),
            result = connection(&*connector, &token, &properties, &mut resume, &output, &mut connection_stop, &mut subscription) => result,
        };
        match result {
            Err(Error::AuthInvalid) => return Err(Error::AuthInvalid),
            Err(Error::Configuration(code)) => return Err(Error::Configuration(code)),
            Err(Error::Cancelled) => return Ok(()),
            _ => {}
        }
        if matches!(result, Err(Error::SessionExpired)) {
            resume = Resume::default();
        }
        emit(&output, Event::Disconnected, &mut stop).await?;
        if matches!(result, Err(Error::InvalidSession)) {
            emit(&output, Event::SessionInvalid, &mut stop).await?;
        }
        // Only a stable connection resets backoff; repeated failures must not spin.
        if connected_at.elapsed() >= Duration::from_secs(60) {
            failures = 0;
        }
        let delay = if matches!(result, Err(Error::InvalidSession)) {
            Duration::from_millis(rand::random_range(1000..=5000))
        } else {
            Duration::from_millis((1000u64 << failures.min(5)) + rand::random_range(0..=1000))
        };
        failures = failures.saturating_add(1);
        tokio::select! {
            _ = cancelled(&mut stop) => return Ok(()),
            _ = tokio::time::sleep(delay) => {}
        }
    }
}

struct Subscription {
    selection: watch::Receiver<Option<(u64, u64)>>,
    sent: Option<(u64, u64)>,
}

async fn connection(
    connector: &dyn WsConnector,
    token: &str,
    properties: &Value,
    resume: &mut Resume,
    output: &mpsc::Sender<Event>,
    stop: &mut watch::Receiver<bool>,
    subscription: &mut Subscription,
) -> Result<(), Error> {
    let conn = timeout(
        Duration::from_secs(30),
        connector.connect(
            resume.url.as_deref().unwrap_or(GATEWAY),
            &[],
            MAX_PAYLOAD as u32,
        ),
    )
    .await
    .map_err(|_| TransportError::Timeout)??;
    let mut socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
    let mut decoder = Decoder::new()?;
    let hello = timeout(Duration::from_secs(30), receive(&mut socket, &mut decoder))
        .await
        .map_err(|_| TransportError::Timeout)??;
    let interval = hello
        .d
        .get("heartbeat_interval")
        .and_then(Value::as_u64)
        .filter(|n| (100..=300_000).contains(n))
        .ok_or(Error::Protocol)?;
    if hello.op != 10 {
        return Err(Error::Protocol);
    }
    let state = Arc::new(Mutex::new(HeartbeatState {
        seq: resume.seq,
        awaiting_ack: false,
    }));
    let sender = socket.sender();
    let heartbeat_state = state.clone();
    let mut heartbeat = AbortOnDrop(tokio::runtime::Handle::current().spawn(async move {
        heartbeat(sender, heartbeat_state, Duration::from_millis(interval)).await
    }));
    let identify = match (&resume.id, resume.seq) {
        (Some(id), Some(seq)) => json!({"op":6,"d":{"token":token,"session_id":id,"seq":seq}}),
        _ => json!({"op":2,"d":{"token":token,"properties":properties,"compress":false}}),
    };
    send(&socket.sender(), identify).await?;
    let mut ready = false;
    loop {
        let payload = tokio::select! {
            biased;
            result = &mut heartbeat.0 => return result.map_err(|_| Error::Cancelled)?,
            changed = subscription.selection.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let desired = *subscription.selection.borrow_and_update();
                update_selection(&socket.sender(), &mut subscription.sent, desired, false).await?;
                continue;
            },
            result = receive(&mut socket, &mut decoder) => result?,
        };
        match payload.op {
            0 => {
                let seq = payload.s.ok_or(Error::Protocol)?;
                resume.seq = Some(seq);
                state.lock().unwrap().seq = Some(seq);
                match payload.t.as_deref() {
                    Some("READY") => {
                        resume.url = payload
                            .d
                            .get("resume_gateway_url")
                            .and_then(Value::as_str)
                            .map(resume_url)
                            .transpose()?;
                        resume.id = Some(
                            payload
                                .d
                                .get("session_id")
                                .and_then(Value::as_str)
                                .ok_or(Error::Protocol)?
                                .to_owned(),
                        );
                        emit(output, Event::Ready, stop).await?;
                    }
                    Some("RESUMED") => emit(output, Event::Ready, stop).await?,
                    _ => {}
                }
                let became_ready = matches!(payload.t.as_deref(), Some("READY" | "RESUMED"));
                emit(output, Event::Dispatch(payload), stop).await?;
                if became_ready {
                    let (ack, wait) = tokio::sync::oneshot::channel();
                    emit(output, Event::ProjectionReady(ack), stop).await?;
                    wait.await.map_err(|_| Error::Cancelled)?;
                    ready = true;
                    let desired = *subscription.selection.borrow_and_update();
                    update_selection(&socket.sender(), &mut subscription.sent, desired, true)
                        .await?;
                }
            }
            1 => {
                let seq = {
                    let mut s = state.lock().unwrap();
                    s.awaiting_ack = true;
                    s.seq
                };
                send(&socket.sender(), json!({"op":1,"d":seq})).await?;
            }
            7 => return Err(Error::Reconnect),
            9 => {
                if payload.d != Value::Bool(true) {
                    *resume = Resume::default();
                }
                return Err(Error::InvalidSession);
            }
            11 => state.lock().unwrap().awaiting_ack = false,
            _ => {}
        }
    }
}

async fn update_selection(
    sender: &GatewaySender,
    sent: &mut Option<(u64, u64)>,
    desired: Option<(u64, u64)>,
    replay: bool,
) -> Result<(), Error> {
    if !replay && *sent == desired {
        return Ok(());
    }
    let mut subscriptions = serde_json::Map::new();
    if let Some((guild, _)) = *sent
        && desired.is_none_or(|(new_guild, _)| new_guild != guild)
    {
        subscriptions.insert(guild.to_string(), json!({"channels":{}}));
    }
    if let Some((guild, channel)) = desired {
        subscriptions.insert(
            guild.to_string(),
            json!({"typing":true,"activities":true,"threads":true,"channels":{channel.to_string(): [[0,99]]}}),
        );
    }
    if !subscriptions.is_empty() {
        send(sender, json!({"op":37,"d":{"subscriptions":subscriptions}})).await?;
    }
    *sent = desired;
    Ok(())
}

fn resume_url(value: &str) -> Result<String, Error> {
    let mut url = url::Url::parse(value).map_err(|_| Error::Protocol)?;
    let host = url.host_str().ok_or(Error::Protocol)?;
    if url.scheme() != "wss"
        || !(host == "discord.gg" || host.ends_with(".discord.gg"))
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return Err(Error::Protocol);
    }
    url.set_query(Some("v=9&encoding=json&compress=zstd-stream"));
    Ok(url.to_string())
}

struct AbortOnDrop<T>(tokio::task::JoinHandle<T>);
impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

async fn heartbeat(
    sender: GatewaySender,
    state: Arc<Mutex<HeartbeatState>>,
    interval: Duration,
) -> Result<(), Error> {
    let jitter = Duration::from_secs_f64(interval.as_secs_f64() * rand::random::<f64>());
    tokio::time::sleep(jitter).await;
    loop {
        let seq = {
            let mut s = state.lock().unwrap();
            if s.awaiting_ack {
                return Err(Error::Heartbeat);
            }
            s.awaiting_ack = true;
            s.seq
        };
        send(&sender, json!({"op":1,"d":seq})).await?;
        tokio::time::sleep(interval).await;
    }
}
async fn send(sender: &GatewaySender, value: Value) -> Result<(), Error> {
    timeout(
        Duration::from_secs(15),
        sender.send(WsFrame::Text(value.to_string())),
    )
    .await
    .map_err(|_| TransportError::Timeout)??;
    Ok(())
}
async fn cancelled(stop: &mut watch::Receiver<bool>) {
    loop {
        if *stop.borrow() {
            return;
        }
        if stop.changed().await.is_err() {
            return;
        }
    }
}
async fn emit(
    output: &mpsc::Sender<Event>,
    event: Event,
    stop: &mut watch::Receiver<bool>,
) -> Result<(), Error> {
    tokio::select! {
        biased;
        _ = cancelled(stop) => Err(Error::Cancelled),
        result = output.send(event) => result.map_err(|_| Error::Cancelled),
    }
}
async fn receive(
    socket: &mut GatewaySocket,
    decoder: &mut Option<Decoder>,
) -> Result<GatewayPayload, Error> {
    let frame = socket.recv().await.ok_or(Error::Reconnect)?;
    let frame = match frame {
        Err(TransportError::Closed {
            code: 4007 | 4009, ..
        }) => return Err(Error::SessionExpired),
        Err(TransportError::Closed { code: 4004, .. }) => return Err(Error::AuthInvalid),
        Err(TransportError::Closed { code, .. })
            if [4010, 4011, 4012, 4013, 4014].contains(&code) =>
        {
            return Err(Error::Configuration(code));
        }
        other => other?,
    };
    // Parsing and decompression run off the session/heartbeat executor threads.
    let mut owned = decoder.take().ok_or(Error::Protocol)?;
    let (returned, result) = tokio::task::spawn_blocking(move || {
        let result = owned.decode(frame);
        (owned, result)
    })
    .await
    .map_err(|_| Error::Cancelled)?;
    *decoder = Some(returned);
    result
}
struct Decoder {
    zstd: zstd::stream::raw::Decoder<'static>,
}
impl Decoder {
    fn new() -> Result<Option<Self>, Error> {
        Ok(Some(Self {
            zstd: zstd::stream::raw::Decoder::new().map_err(|_| Error::Protocol)?,
        }))
    }
    fn decode(&mut self, frame: WsFrame) -> Result<GatewayPayload, Error> {
        use zstd::stream::raw::{InBuffer, Operation, OutBuffer};
        let bytes = match frame {
            WsFrame::Text(text) => text.into_bytes(),
            WsFrame::Binary(data) => {
                let mut input = InBuffer::around(&data);
                let mut bytes = Vec::new();
                loop {
                    let before = input.pos();
                    let mut chunk = [0; 65536];
                    let mut output = OutBuffer::around(&mut chunk);
                    self.zstd
                        .run(&mut input, &mut output)
                        .map_err(|_| Error::Protocol)?;
                    let n = output.pos();
                    if bytes.len() + n > MAX_PAYLOAD {
                        return Err(TransportError::TooLarge.into());
                    }
                    bytes.extend_from_slice(&chunk[..n]);
                    if input.pos() == data.len() && n < chunk.len() {
                        break;
                    }
                    if input.pos() == before && n == 0 {
                        return Err(Error::Protocol);
                    }
                }
                bytes
            }
        };
        if bytes.len() > MAX_PAYLOAD {
            return Err(TransportError::TooLarge.into());
        }
        serde_json::from_slice(&bytes).map_err(|_| Error::Protocol)
    }
}

/// Auth-free integration probe, using the same bounded socket and decoder as a session.
pub async fn probe(connector: &dyn WsConnector) -> Result<u64, Error> {
    timeout(Duration::from_secs(30), async {
        let conn = connector.connect(GATEWAY, &[], MAX_PAYLOAD as u32).await?;
        let mut socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        let hello = receive(&mut socket, &mut Decoder::new()?).await?;
        if hello.op != 10 {
            return Err(Error::Protocol);
        }
        hello
            .d
            .get("heartbeat_interval")
            .and_then(Value::as_u64)
            .filter(|n| *n > 0)
            .ok_or(Error::Protocol)
    })
    .await
    .map_err(|_| TransportError::Timeout)?
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::{HttpHeader, WsConn};
    struct Fake {
        incoming: tokio::sync::Mutex<mpsc::Receiver<Result<WsFrame, TransportError>>>,
        outgoing: mpsc::Sender<Value>,
        closes: Mutex<Vec<u16>>,
    }
    #[async_trait::async_trait]
    impl WsConn for Fake {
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
                panic!("expected JSON");
            };
            self.outgoing
                .send(serde_json::from_str(&text).unwrap())
                .await
                .map_err(|_| TransportError::Cancelled)
        }
        fn close(&self, code: u16, _: &str) {
            self.closes.lock().unwrap().push(code);
        }
    }
    struct Connector(Arc<Fake>);
    #[async_trait::async_trait]
    impl WsConnector for Connector {
        async fn connect(
            &self,
            _: &str,
            _: &[HttpHeader],
            max: u32,
        ) -> Result<Arc<dyn WsConn>, TransportError> {
            assert_eq!(max, MAX_PAYLOAD as u32);
            Ok(self.0.clone())
        }
    }
    type Input = mpsc::Sender<Result<WsFrame, TransportError>>;
    fn fake() -> (Arc<Fake>, Input, mpsc::Receiver<Value>) {
        let (tx, rx) = mpsc::channel(32);
        let (outgoing, outgoing_rx) = mpsc::channel(32);
        (
            Arc::new(Fake {
                incoming: tokio::sync::Mutex::new(rx),
                outgoing,
                closes: Mutex::new(vec![]),
            }),
            tx,
            outgoing_rx,
        )
    }
    async fn input(tx: &Input, value: Value) {
        tx.send(Ok(WsFrame::Text(value.to_string()))).await.unwrap();
    }
    #[tokio::test]
    async fn identify_ready_resume_and_auth_failure() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn.clone())),
            "test-token".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":10000}})).await;
        let identify = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 2 {
                break value;
            }
        };
        assert_eq!(identify["op"], 2);
        input(
            &tx,
            json!({"op":0,"t":"READY","s":42,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: false })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(()).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        input(&tx, json!({"op":7})).await;
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":10000}})).await;
        let resume = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 6 {
                break value;
            }
        };
        assert_eq!(resume["d"]["seq"], 42);
        assert_eq!(resume["d"]["session_id"], "session");
        tx.send(Err(TransportError::Closed {
            code: 4004,
            reason: "invalid".into(),
        }))
        .await
        .unwrap();
        assert!(matches!(task.await.unwrap(), Err(Error::AuthInvalid)));
        assert!(conn.closes.lock().unwrap().iter().all(|code| *code == 4000));
        drop(stop);
    }
    #[tokio::test]
    async fn member_subscription_tracks_selection_and_replays_after_resume() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (select, selection) = watch::channel(Some((1, 2)));
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 2 {
                break;
            }
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { .. })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(()).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        let expected = json!({"op":37,"d":{"subscriptions":{"1":{"typing":true,"activities":true,"threads":true,"channels":{"2":[[0,99]]}}}}});
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(value, expected);
                break;
            }
        }
        select.send_replace(Some((1, 5)));
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value["d"]["subscriptions"]["1"]["channels"],
                    json!({"5":[[0,99]]})
                );
                break;
            }
        }
        select.send_replace(Some((3, 4)));
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value,
                    json!({"op":37,"d":{"subscriptions":{"1":{"channels":{}},"3":{"typing":true,"activities":true,"threads":true,"channels":{"4":[[0,99]]}}}}})
                );
                break;
            }
        }
        input(&tx, json!({"op":7})).await;
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 6 {
                break;
            }
        }
        input(&tx, json!({"op":0,"t":"RESUMED","s":2,"d":{}})).await;
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(()).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value["d"]["subscriptions"]["3"]["channels"]["4"],
                    json!([[0, 99]])
                );
                break;
            }
        }
        select.send_replace(None);
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value,
                    json!({"op":37,"d":{"subscriptions":{"3":{"channels":{}}}}})
                );
                break;
            }
        }
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }
    #[tokio::test(start_paused = true)]
    async fn heartbeat_requires_ack_and_carries_latest_sequence() {
        let (conn, _tx, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        let state = Arc::new(Mutex::new(HeartbeatState {
            seq: Some(7),
            awaiting_ack: false,
        }));
        let state2 = state.clone();
        let sender = socket.sender();
        let task =
            tokio::spawn(async move { heartbeat(sender, state2, Duration::from_secs(1)).await });
        assert_eq!(sent.recv().await.unwrap(), json!({"op":1,"d":7}));
        {
            let mut state = state.lock().unwrap();
            state.seq = Some(8);
            state.awaiting_ack = false;
        }
        assert_eq!(sent.recv().await.unwrap(), json!({"op":1,"d":8}));
        assert!(matches!(task.await.unwrap(), Err(Error::Heartbeat)));
    }
    #[tokio::test]
    async fn cancellation_ends_blocked_receive_and_closes_socket() {
        let (conn, _tx, _sent) = fake();
        let (events, mut rx) = mpsc::channel(1);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn.clone())),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        rx.recv().await.unwrap();
        tokio::task::yield_now().await;
        stop.send(true).unwrap();
        timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(*conn.closes.lock().unwrap(), vec![4000]);
    }
    #[test]
    fn resume_endpoint_cannot_exfiltrate_credentials() {
        assert!(
            resume_url("wss://gateway-us-east1.discord.gg")
                .unwrap()
                .contains("compress=zstd-stream")
        );
        for url in [
            "wss://discord.gg.evil.test",
            "ws://gateway.discord.gg",
            "wss://user@gateway.discord.gg",
            "wss://gateway.discord.gg:8443",
        ] {
            assert!(resume_url(url).is_err());
        }
    }
    #[test]
    fn compressed_payloads_and_invalid_json() {
        let mut decoder = Decoder::new().unwrap().unwrap();
        let data = br#"{"op":10,"d":{"heartbeat_interval":41250}}"#;
        let compressed = zstd::stream::encode_all(data.as_slice(), 0).unwrap();
        assert_eq!(decoder.decode(WsFrame::Binary(compressed)).unwrap().op, 10);
        assert!(decoder.decode(WsFrame::Text("not JSON".into())).is_err());
    }
}
