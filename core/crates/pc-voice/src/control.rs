//! Control-plane composition. Gateway signaling, discovery and real native DAVE
//! remain explicit caller boundaries; no media or cryptographic readiness is fabricated.
use crate::{
    Effect, Failure, Input, Mode, Phase, Target, TransportKey, VoiceMachine,
    driver::DaveEnvelope,
    session::{Payload, SessionError, SocketSession},
    wire,
};
use pc_transport::WsConnector;
use std::{
    collections::VecDeque,
    future::Future,
    net::{IpAddr, SocketAddr},
    pin::Pin,
    sync::Arc,
    time::Duration,
};
use tokio::{sync::mpsc, time::Instant};

pub struct Config {
    pub phase_timeout_ms: u64,
    pub max_dave_version: u16,
    pub missing_dave_version: Option<u16>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    Config,
    Backpressure,
    Machine(Failure),
}
#[derive(Clone, Debug)]
pub enum Command {
    Signal(Input),
    Dave {
        generation: u64,
        socket_epoch: u64,
        frame: DaveEnvelope,
    },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Join {
        generation: u64,
        target: Target,
    },
    Leave {
        guild: u64,
    },
    Discover {
        generation: u64,
        socket_epoch: u64,
        peer: SocketAddr,
        ssrc: u32,
    },
    Dave {
        generation: u64,
        socket_epoch: u64,
        frame: DaveEnvelope,
    },
    Speaking {
        generation: u64,
        socket_epoch: u64,
        user_id: u64,
        ssrc: u32,
        speaking: u64,
    },
    InitDave {
        generation: u64,
        dave_epoch: u64,
        version: u16,
    },
    Key {
        generation: u64,
        socket_epoch: u64,
        mode: Mode,
        key: TransportKey,
    },
    State {
        generation: u64,
        phase: Phase,
    },
    Failed(Failure),
    TransportFault(SessionError),
}
type Connect = Pin<Box<dyn Future<Output = Result<SocketSession, SessionError>> + Send>>;
struct Opening {
    generation: u64,
    epoch: u64,
    future: Connect,
}
/// Run this future under an owner which handles terminal errors by leaving the
/// main gateway voice state. Dropping it closes/aborts the owned socket.
pub struct Control {
    config: Config,
    connector: Arc<dyn WsConnector>,
    machine: VoiceMachine,
    commands: mpsc::Receiver<Command>,
    events: mpsc::Sender<Event>,
    socket: Option<SocketSession>,
    tags: Option<(u64, u64)>,
    opening: Option<Opening>,
    effects: VecDeque<Effect>,
    start: Instant,
    failure: Option<Failure>,
}
impl Control {
    pub fn new(
        config: Config,
        connector: Arc<dyn WsConnector>,
    ) -> Result<(Self, mpsc::Sender<Command>, mpsc::Receiver<Event>), Error> {
        if !(1..=60_000).contains(&config.phase_timeout_ms)
            || config
                .missing_dave_version
                .is_some_and(|v| v > config.max_dave_version)
        {
            return Err(Error::Config);
        }
        let (tx, commands) = mpsc::channel(32);
        let (events, rx) = mpsc::channel(32);
        Ok((
            Self {
                machine: VoiceMachine::new(config.phase_timeout_ms),
                config,
                connector,
                commands,
                events,
                socket: None,
                tags: None,
                opening: None,
                effects: VecDeque::new(),
                start: Instant::now(),
                failure: None,
            },
            tx,
            rx,
        ))
    }
    fn emit(&self, event: Event) -> Result<(), Error> {
        self.events.try_send(event).map_err(|_| Error::Backpressure)
    }
    fn now(&self) -> u64 {
        self.start.elapsed().as_millis().min(u64::MAX as u128) as u64
    }
    fn apply(&mut self, input: Input) {
        let input = if matches!(&input, Input::Hello { generation, socket_epoch, interval_ms } if self.tags == Some((*generation,*socket_epoch)) && (*interval_ms == 0 || *interval_ms > 120_000))
        {
            Input::Abort(Failure::Protocol)
        } else {
            input
        };
        self.effects.extend(self.machine.step(self.now(), input));
    }
    async fn close(&mut self) {
        self.opening = None;
        self.tags = None;
        if let Some(socket) = self.socket.take() {
            socket.shutdown().await;
        }
    }
    async fn flush(&mut self) -> Result<(), Error> {
        while let Some(effect) = self.effects.pop_front() {
            match effect {
                Effect::Open {
                    generation,
                    socket_epoch,
                    endpoint,
                } => {
                    self.close().await;
                    self.tags = Some((generation, socket_epoch));
                    let connector = self.connector.clone();
                    let version = self.config.max_dave_version;
                    self.opening = Some(Opening {
                        generation,
                        epoch: socket_epoch,
                        future: Box::pin(async move {
                            SocketSession::connect(
                                connector,
                                &endpoint,
                                generation,
                                socket_epoch,
                                version,
                            )
                            .await
                        }),
                    });
                }
                Effect::Close { socket_epoch } => {
                    if self.tags.is_some_and(|(_, e)| e == socket_epoch) {
                        self.close().await;
                    }
                }
                Effect::Join { generation, target } => {
                    self.emit(Event::Join { generation, target })?
                }
                Effect::Leave { guild } => self.emit(Event::Leave { guild })?,
                Effect::State(phase) => self.emit(Event::State {
                    generation: self.machine.generation(),
                    phase,
                })?,
                Effect::Failed(reason) => {
                    self.failure = Some(reason);
                    self.emit(Event::Failed(reason))?;
                }
                Effect::InitDave {
                    generation,
                    dave_epoch,
                    version,
                } => self.emit(Event::InitDave {
                    generation,
                    dave_epoch,
                    version,
                })?,
                Effect::Discover {
                    generation,
                    socket_epoch,
                    address,
                    ssrc,
                } => match address.parse() {
                    Ok(peer) => self.emit(Event::Discover {
                        generation,
                        socket_epoch,
                        peer,
                        ssrc,
                    })?,
                    Err(_) => self.apply(Input::Abort(Failure::Protocol)),
                },
                send => {
                    let result = self
                        .socket
                        .as_ref()
                        .ok_or(SessionError::Closed(1000))
                        .and_then(|s| s.send_effect(&send));
                    if let Err(error) = result {
                        self.emit(Event::TransportFault(error))?;
                        self.effects.clear();
                        self.apply(Input::Abort(Failure::Protocol));
                    }
                }
            }
        }
        Ok(())
    }
    fn wire(&mut self, generation: u64, epoch: u64, payload: Payload) -> Result<(), Error> {
        if self.tags != Some((generation, epoch)) {
            return Ok(());
        }
        match payload {
            Payload::Dave(frame) => {
                let bytes = frame.as_bytes();
                if bytes.len() < 3 {
                    self.apply(Input::Abort(Failure::Protocol));
                } else {
                    self.apply(Input::Sequence {
                        generation,
                        socket_epoch: epoch,
                        seq: u16::from_be_bytes([bytes[0], bytes[1]]) as u64,
                    });
                    self.emit(Event::Dave {
                        generation,
                        socket_epoch: epoch,
                        frame,
                    })?;
                }
            }
            Payload::Text(message) => {
                for input in message.coordinator_inputs(generation, epoch) {
                    self.apply(input);
                }
                match message.event {
                    wire::Event::Ready {
                        ssrc,
                        ip,
                        port,
                        modes,
                    } => {
                        if let Ok(ip) = ip.parse::<IpAddr>() {
                            if port != 0 {
                                self.apply(Input::VoiceReady {
                                    generation,
                                    socket_epoch: epoch,
                                    ssrc,
                                    address: SocketAddr::new(ip, port).to_string(),
                                    modes,
                                });
                            } else {
                                self.apply(Input::Abort(Failure::Protocol));
                            }
                        } else {
                            self.apply(Input::Abort(Failure::Protocol));
                        }
                    }
                    wire::Event::Speaking {
                        user_id,
                        ssrc,
                        speaking,
                    } => {
                        self.emit(Event::Speaking {
                            generation,
                            socket_epoch: epoch,
                            user_id,
                            ssrc,
                            speaking,
                        })?;
                    }
                    wire::Event::Description {
                        mode,
                        key,
                        dave_version,
                    } => {
                        let version = dave_version.or(self.config.missing_dave_version);
                        let mode = match mode.as_str() {
                            "aead_aes256_gcm_rtpsize" => Some(Mode::Aes256GcmRtpSize),
                            "aead_xchacha20_poly1305_rtpsize" => {
                                Some(Mode::XChaCha20Poly1305RtpSize)
                            }
                            _ => None,
                        };
                        match (mode, version) {
                            (Some(mode), Some(version))
                                if version <= self.config.max_dave_version
                                    && self.machine.phase() == Phase::Describing =>
                            {
                                self.apply(wire::description_input(
                                    generation, epoch, mode, &key, version,
                                ));
                                if self.machine.phase() != Phase::Failed {
                                    self.emit(Event::Key {
                                        generation,
                                        socket_epoch: epoch,
                                        mode,
                                        key,
                                    })?;
                                }
                            }
                            _ => self.apply(Input::Abort(Failure::Protocol)),
                        }
                    }
                    _ => {}
                }
            }
        }
        Ok(())
    }
    /// AEAD senders remain caller-owned across resume; this control plane never
    /// recreates them or treats a Description/Ready event as encrypted media.
    pub async fn run(mut self) -> Result<(), Error> {
        enum Next {
            Command(Option<Command>),
            Open((u64, u64), Result<SocketSession, SessionError>),
            Frame(Option<Result<crate::session::Received, SessionError>>),
            Tick,
        }
        loop {
            self.flush().await?;
            if self.machine.phase() == Phase::Failed {
                self.close().await;
                return Err(Error::Machine(self.failure.unwrap_or(Failure::Protocol)));
            }
            let due = self
                .machine
                .next_deadline()
                .and_then(|ms| self.start.checked_add(Duration::from_millis(ms)));
            let next = tokio::select! {
                command = self.commands.recv() => Next::Command(command),
                result = async { match self.opening.as_mut() { Some(o) => ((o.generation,o.epoch),o.future.as_mut().await), None => std::future::pending().await } } => Next::Open(result.0,result.1),
                frame = async { match self.socket.as_mut() { Some(s) => s.receive().await, None => std::future::pending().await } } => Next::Frame(frame),
                _ = async { match due { Some(due) => tokio::time::sleep_until(due).await, None => std::future::pending().await } } => Next::Tick,
            };
            match next {
                Next::Command(None) | Next::Command(Some(Command::Signal(Input::Cancel))) => {
                    self.apply(Input::Cancel);
                    self.flush().await?;
                    self.close().await;
                    return Ok(());
                }
                Next::Command(Some(Command::Signal(input))) => self.apply(input),
                Next::Command(Some(Command::Dave {
                    generation,
                    socket_epoch,
                    frame,
                })) => {
                    if self.tags == Some((generation, socket_epoch))
                        && self
                            .socket
                            .as_ref()
                            .is_none_or(|s| s.send_dave(generation, socket_epoch, frame).is_err())
                    {
                        self.apply(Input::Abort(Failure::Protocol));
                    }
                }
                Next::Open(tags, result) => {
                    self.opening = None;
                    match result {
                        Ok(socket) if self.tags == Some(tags) => self.socket = Some(socket),
                        Ok(socket) => socket.shutdown().await,
                        Err(error) => {
                            self.emit(Event::TransportFault(error))?;
                            self.apply(Input::Abort(Failure::Protocol));
                        }
                    }
                }
                Next::Frame(Some(Ok(frame))) => {
                    self.wire(frame.generation, frame.socket_epoch, frame.payload)?
                }
                Next::Frame(result) => {
                    let error = result
                        .and_then(Result::err)
                        .unwrap_or(SessionError::Closed(1000));
                    let code = match error {
                        SessionError::Closed(code) => code,
                        _ => 1000,
                    };
                    self.emit(Event::TransportFault(error))?;
                    if let Some((generation, epoch)) = self.tags {
                        self.apply(Input::Disconnected {
                            generation,
                            socket_epoch: epoch,
                            resumable: matches!(code, 1006 | 4015),
                            code,
                        });
                    }
                }
                Next::Tick => self.apply(Input::Tick),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Secret;
    use pc_transport::{HttpHeader, TransportError, WsConn, WsFrame};
    use std::sync::{
        Mutex,
        atomic::{AtomicUsize, Ordering},
    };
    use tokio::task::JoinHandle;
    struct FakeSocket {
        input: tokio::sync::Mutex<mpsc::Receiver<Result<WsFrame, TransportError>>>,
        output: mpsc::Sender<WsFrame>,
        closed: AtomicUsize,
    }
    #[async_trait::async_trait]
    impl WsConn for FakeSocket {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.input
                .lock()
                .await
                .recv()
                .await
                .unwrap_or(Err(TransportError::Cancelled))
        }
        async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
            self.output
                .send(frame)
                .await
                .map_err(|_| TransportError::Cancelled)
        }
        fn close(&self, _: u16, _: &str) {
            self.closed.fetch_add(1, Ordering::SeqCst);
        }
    }
    struct FakeConnector {
        sockets: Mutex<VecDeque<Arc<FakeSocket>>>,
        stall: bool,
        active: AtomicUsize,
    }
    struct Active<'a>(&'a AtomicUsize);
    impl Drop for Active<'_> {
        fn drop(&mut self) {
            self.0.fetch_sub(1, Ordering::SeqCst);
        }
    }
    #[async_trait::async_trait]
    impl WsConnector for FakeConnector {
        async fn connect(
            &self,
            url: &str,
            headers: &[HttpHeader],
            _: u32,
        ) -> Result<Arc<dyn WsConn>, TransportError> {
            assert_eq!(url, "wss://test.discord.media/?v=8");
            assert!(headers.is_empty());
            self.active.fetch_add(1, Ordering::SeqCst);
            let _active = Active(&self.active);
            if self.stall {
                std::future::pending().await
            } else {
                self.sockets
                    .lock()
                    .unwrap()
                    .pop_front()
                    .map(|s| s as Arc<dyn WsConn>)
                    .ok_or(TransportError::Cancelled)
            }
        }
    }
    struct Peer {
        input: mpsc::Sender<Result<WsFrame, TransportError>>,
        output: mpsc::Receiver<WsFrame>,
        socket: Arc<FakeSocket>,
    }
    fn peer() -> Peer {
        let (tx, rx) = mpsc::channel(64);
        let (out_tx, out_rx) = mpsc::channel(64);
        Peer {
            input: tx,
            output: out_rx,
            socket: Arc::new(FakeSocket {
                input: tokio::sync::Mutex::new(rx),
                output: out_tx,
                closed: AtomicUsize::new(0),
            }),
        }
    }
    async fn signal(tx: &mpsc::Sender<Command>, input: Input) {
        tx.send(Command::Signal(input)).await.unwrap();
    }
    async fn event(rx: &mut mpsc::Receiver<Event>, predicate: impl Fn(&Event) -> bool) -> Event {
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let value = rx.recv().await.expect("control event stream closed");
                assert!(
                    !matches!(value, Event::Failed(_)),
                    "unexpected failure: {value:?}"
                );
                if predicate(&value) {
                    return value;
                }
            }
        })
        .await
        .expect("missing control event")
    }
    async fn packet(peer: &mut Peer) -> serde_json::Value {
        match tokio::time::timeout(Duration::from_secs(2), peer.output.recv())
            .await
            .unwrap()
            .unwrap()
        {
            WsFrame::Text(text) => serde_json::from_str(&text).unwrap(),
            _ => panic!("expected text"),
        }
    }
    async fn text(peer: &Peer, value: serde_json::Value) {
        peer.input
            .send(Ok(WsFrame::Text(value.to_string())))
            .await
            .unwrap();
    }
    fn config() -> Config {
        Config {
            phase_timeout_ms: 1000,
            max_dave_version: 1,
            missing_dave_version: None,
        }
    }
    struct Harness {
        tx: mpsc::Sender<Command>,
        rx: mpsc::Receiver<Event>,
        task: JoinHandle<Result<(), Error>>,
        first: Peer,
        second: Peer,
    }
    async fn discovery(reverse: bool) -> Harness {
        let mut first = peer();
        let second = peer();
        let connector = Arc::new(FakeConnector {
            sockets: Mutex::new(VecDeque::from([
                first.socket.clone(),
                second.socket.clone(),
            ])),
            stall: false,
            active: AtomicUsize::new(0),
        });
        let (control, tx, mut rx) = Control::new(config(), connector).unwrap();
        let task = tokio::spawn(control.run());
        signal(
            &tx,
            Input::Join(Target {
                guild: 1,
                channel: 2,
                user: 3,
                stage: false,
            }),
        )
        .await;
        event(&mut rx, |e| matches!(e, Event::Join { generation: 1, .. })).await;
        let own = Input::OwnState {
            generation: 1,
            guild: 1,
            channel: Some(2),
            user: 3,
            session: Secret::new("fixture-session"),
        };
        let server = Input::Server {
            generation: 1,
            guild: 1,
            endpoint: "test.discord.media".into(),
            token: Secret::new("fixture-token"),
        };
        let (a, b) = if reverse {
            (server, own)
        } else {
            (own, server)
        };
        signal(&tx, a).await;
        signal(&tx, b).await;
        let hello = serde_json::json!({"op":8,"d":{"heartbeat_interval":100}});
        let ready = serde_json::json!({"op":2,"seq":2,"d":{"ssrc":7,"ip":"127.0.0.1","port":5000,"modes":["aead_aes256_gcm_rtpsize"]}});
        let (a, b) = if reverse {
            (ready, hello)
        } else {
            (hello, ready)
        };
        text(&first, a).await;
        text(&first, b).await;
        assert_eq!(packet(&mut first).await["op"], 0);
        let discovery = event(&mut rx, |e| matches!(e, Event::Discover { .. })).await;
        assert!(matches!(discovery,Event::Discover{peer,ssrc:7,..} if peer.port()==5000));
        Harness {
            tx,
            rx,
            task,
            first,
            second,
        }
    }
    async fn ready(reverse: bool) -> Harness {
        let mut h = discovery(reverse).await;
        signal(
            &h.tx,
            Input::Discovered {
                generation: 1,
                socket_epoch: 1,
                address: "127.0.0.1".into(),
                port: 6000,
            },
        )
        .await;
        assert_eq!(packet(&mut h.first).await["op"], 1);
        text(&h.first,serde_json::json!({"op":4,"seq":3,"d":{"mode":"aead_aes256_gcm_rtpsize","secret_key":vec![0;32],"dave_protocol_version":1}})).await;
        event(&mut h.rx, |e| {
            matches!(e, Event::InitDave { dave_epoch: 1, .. })
        })
        .await;
        // Synthetic adapter assertion tests CONTROL gating, not actual DAVE crypto.
        signal(
            &h.tx,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        )
        .await;
        event(&mut h.rx, |e| {
            matches!(
                e,
                Event::State {
                    phase: Phase::Ready,
                    ..
                }
            )
        })
        .await;
        h
    }
    #[tokio::test(start_paused = true)]
    async fn orders_reach_gated_ready_and_cancel_closes() {
        for reverse in [false, true] {
            let h = ready(reverse).await;
            signal(&h.tx, Input::Cancel).await;
            assert_eq!(h.task.await.unwrap(), Ok(()));
            assert_eq!(h.first.socket.closed.load(Ordering::SeqCst), 1);
        }
    }
    #[tokio::test(start_paused = true)]
    async fn discovery_pending_keeps_heartbeat_and_ack_progress() {
        let mut h = discovery(false).await;
        tokio::time::advance(Duration::from_millis(100)).await;
        let heartbeat = packet(&mut h.first).await;
        assert_eq!(heartbeat["op"], 3);
        assert_eq!(heartbeat["d"]["t"], 1);
        text(&h.first, serde_json::json!({"op":6,"seq":7,"d":{"t":1}})).await;
        // A DAVE frame is a deterministic receive barrier after the preceding ACK.
        h.first
            .input
            .send(Ok(WsFrame::Binary(vec![0, 8, 26])))
            .await
            .unwrap();
        event(&mut h.rx, |e| matches!(e, Event::Dave { .. })).await;
        tokio::time::advance(Duration::from_millis(100)).await;
        let heartbeat = packet(&mut h.first).await;
        assert_eq!(heartbeat["d"]["t"], 2);
        assert_eq!(heartbeat["d"]["seq_ack"], 8);
        signal(&h.tx, Input::Cancel).await;
        assert_eq!(h.task.await.unwrap(), Ok(()));
    }
    #[tokio::test(start_paused = true)]
    async fn resume_preserves_sequence_without_select_and_rejects_old_epoch() {
        let mut h = ready(false).await;
        h.first
            .input
            .send(Err(TransportError::Closed {
                code: 1006,
                reason: "fixture".into(),
            }))
            .await
            .unwrap();
        text(
            &h.second,
            serde_json::json!({"op":8,"d":{"heartbeat_interval":100}}),
        )
        .await;
        let resume = packet(&mut h.second).await;
        assert_eq!(resume["op"], 7);
        assert_eq!(resume["d"]["seq_ack"], 3);
        text(&h.second, serde_json::json!({"op":9,"seq":4,"d":null})).await;
        event(&mut h.rx, |e| {
            matches!(
                e,
                Event::State {
                    phase: Phase::Ready,
                    ..
                }
            )
        })
        .await;
        signal(
            &h.tx,
            Input::Discovered {
                generation: 1,
                socket_epoch: 1,
                address: "127.0.0.1".into(),
                port: 9999,
            },
        )
        .await;
        signal(
            &h.tx,
            Input::Hello {
                generation: 1,
                socket_epoch: 1,
                interval_ms: u64::MAX,
            },
        )
        .await;
        h.second
            .input
            .send(Ok(WsFrame::Binary(vec![0, 5, 26])))
            .await
            .unwrap();
        event(&mut h.rx, |e| {
            matches!(
                e,
                Event::Dave {
                    socket_epoch: 2,
                    ..
                }
            )
        })
        .await;
        assert!(h.second.output.try_recv().is_err());
        signal(&h.tx, Input::Cancel).await;
        assert_eq!(h.task.await.unwrap(), Ok(()));
        assert_eq!(h.first.socket.closed.load(Ordering::SeqCst), 1);
        assert_eq!(h.second.socket.closed.load(Ordering::SeqCst), 1);
    }
    #[tokio::test(start_paused = true)]
    async fn connection_deadline_cancels_owned_connect_future() {
        let connector = Arc::new(FakeConnector {
            sockets: Mutex::new(VecDeque::new()),
            stall: true,
            active: AtomicUsize::new(0),
        });
        let (control, tx, mut rx) = Control::new(config(), connector.clone()).unwrap();
        let task = tokio::spawn(control.run());
        signal(
            &tx,
            Input::Join(Target {
                guild: 1,
                channel: 2,
                user: 3,
                stage: false,
            }),
        )
        .await;
        event(&mut rx, |e| matches!(e, Event::Join { .. })).await;
        signal(
            &tx,
            Input::OwnState {
                generation: 1,
                guild: 1,
                channel: Some(2),
                user: 3,
                session: Secret::new("session"),
            },
        )
        .await;
        signal(
            &tx,
            Input::Server {
                generation: 1,
                guild: 1,
                endpoint: "test.discord.media".into(),
                token: Secret::new("token"),
            },
        )
        .await;
        assert_eq!(task.await.unwrap(), Err(Error::Machine(Failure::Timeout)));
        assert_eq!(connector.active.load(Ordering::SeqCst), 0);
    }
    #[tokio::test(start_paused = true)]
    async fn adapter_queue_overflow_is_terminal() {
        let connector = Arc::new(FakeConnector {
            sockets: Mutex::new(VecDeque::new()),
            stall: false,
            active: AtomicUsize::new(0),
        });
        let (control, tx, _rx) = Control::new(config(), connector).unwrap();
        let task = tokio::spawn(control.run());
        for channel in 1..=20 {
            if tx
                .send(Command::Signal(Input::Join(Target {
                    guild: 1,
                    channel,
                    user: 3,
                    stage: false,
                })))
                .await
                .is_err()
            {
                break;
            }
        }
        assert_eq!(task.await.unwrap(), Err(Error::Backpressure));
    }
    #[tokio::test(start_paused = true)]
    async fn dave_loss_waits_for_new_epoch() {
        let mut h = ready(false).await;
        signal(
            &h.tx,
            Input::DaveLost {
                generation: 1,
                dave_epoch: 1,
            },
        )
        .await;
        event(&mut h.rx, |e| {
            matches!(e, Event::InitDave { dave_epoch: 2, .. })
        })
        .await;
        signal(
            &h.tx,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        )
        .await;
        h.first
            .input
            .send(Ok(WsFrame::Binary(vec![0, 4, 26])))
            .await
            .unwrap();
        loop {
            let e = h.rx.recv().await.unwrap();
            assert!(!matches!(
                e,
                Event::State {
                    phase: Phase::Ready,
                    ..
                }
            ));
            if matches!(e, Event::Dave { .. }) {
                break;
            }
        }
        signal(
            &h.tx,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 2,
            },
        )
        .await;
        event(&mut h.rx, |e| {
            matches!(
                e,
                Event::State {
                    phase: Phase::Ready,
                    ..
                }
            )
        })
        .await;
        signal(&h.tx, Input::Cancel).await;
        assert_eq!(h.task.await.unwrap(), Ok(()));
    }
}
