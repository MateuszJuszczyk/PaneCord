use super::message::*;
use crate::{
    driver::tasks::error::DaveReinitError,
    events::CoreContext,
    model::{
        payload::{Heartbeat, Speaking},
        CloseCode as VoiceCloseCode,
        Event as GatewayEvent,
        FromPrimitive,
        SpeakingState,
    },
    ws::{Error as WsError, WsStream},
    ConnectionInfo,
};
use flume::Receiver;
use rand::{distr::Uniform, Rng};
use serenity_voice_model::{
    id::UserId,
    payload::{
        DaveMlsCommitWelcome,
        DaveMlsInvalidCommitWelcome,
        DaveMlsKeyPackage,
        DaveMlsProposalsOperationType,
        DaveTransitionReady,
    },
};
use std::{
    collections::{HashMap, HashSet},
    num::NonZeroU16,
    sync::{
        atomic::{AtomicU16, Ordering},
        Arc,
        RwLock,
    },
    time::Duration,
};
use tokio::{
    select,
    time::{sleep_until, Instant},
};
#[cfg(feature = "tungstenite")]
use tokio_tungstenite::tungstenite::protocol::frame::coding::CloseCode;
use tracing::{debug, info, instrument, trace, warn};

const SINK_WANTS_INTERVAL: Duration = Duration::from_secs(5);

pub(crate) struct AuxNetwork {
    rx: Receiver<WsMessage>,
    ws_client: WsStream,
    dont_send: bool,

    ssrc: u32,
    heartbeat_interval: Duration,

    speaking: SpeakingState,
    last_heartbeat_nonce: Option<u64>,
    #[cfg(feature = "panecord-require-dave")]
    missed_heartbeats: u8,
    #[cfg(feature = "panecord-require-dave")]
    last_heartbeat_sent: Option<Instant>,

    attempt_idx: usize,
    info: ConnectionInfo,

    dave_session: Arc<RwLock<Option<davey::DaveSession>>>,
    dave_protocol_version: Arc<AtomicU16>,
    dave_pending_transitions: HashMap<u16, u16>,
    recognized_user_ids: HashSet<UserId>,

    #[cfg(feature = "receive")]
    ssrc_signalling: Arc<SsrcTracker>,
}

impl AuxNetwork {
    pub(crate) fn new(
        evt_rx: Receiver<WsMessage>,
        ws_client: WsStream,
        ssrc: u32,
        heartbeat_interval: f64,
        attempt_idx: usize,
        info: ConnectionInfo,
        dave_session: Arc<RwLock<Option<davey::DaveSession>>>,
        dave_protocol_version: Arc<AtomicU16>,
        #[cfg(feature = "receive")] ssrc_signalling: Arc<SsrcTracker>,
    ) -> Self {
        let mut recognized_user_ids = HashSet::new();

        recognized_user_ids.insert(info.user_id.into());

        Self {
            rx: evt_rx,
            ws_client,
            dont_send: false,

            ssrc,
            heartbeat_interval: Duration::from_secs_f64(heartbeat_interval / 1000.0),

            speaking: SpeakingState::empty(),
            last_heartbeat_nonce: None,
            #[cfg(feature = "panecord-require-dave")]
            missed_heartbeats: 0,
            #[cfg(feature = "panecord-require-dave")]
            last_heartbeat_sent: None,

            attempt_idx,
            info,

            dave_session,
            dave_protocol_version,
            dave_pending_transitions: HashMap::new(),
            recognized_user_ids,

            #[cfg(feature = "receive")]
            ssrc_signalling,
        }
    }

    #[instrument(skip(self))]
    async fn run(&mut self, interconnect: &mut Interconnect) {
        let mut next_heartbeat = Instant::now() + self.heartbeat_interval;
        #[cfg(feature = "panecord-require-dave")]
        let camera_receives = self
            .ws_client
            .camera()
            .is_some_and(|camera| camera.receives_video());
        #[cfg(not(feature = "panecord-require-dave"))]
        let camera_receives = false;
        let mut next_sink_wants = Instant::now();

        loop {
            let mut ws_error = false;
            let mut should_reconnect = false;
            let mut needs_new_session = false;
            let mut ws_reason = None;

            let hb = sleep_until(next_heartbeat);

            select! {
                // Biased polling (polling from top to bottom) is needed to process WebSocket events
                // queued in the initial handshake (messages before SessionDescription). One of the
                // events queued is ClientsConnect, which is needed to correctly keep track of
                // recognized_user_ids and to correctly process DaveMlsProposals.
                biased;

                () = hb => {
                    ws_error = match self.send_heartbeat().await {
                        Err(e) => {
                            should_reconnect = ws_error_is_not_final(&e);
                            ws_reason = Some((&e).into());
                            true
                        },
                        _ => false,
                    };
                    next_heartbeat = self.next_heartbeat();
                }
                inner_msg = self.rx.recv_async() => {
                    match inner_msg {
                        Ok(WsMessage::Ws(data, replayed)) => {
                            self.ws_client = *data;
                            next_heartbeat = self.next_heartbeat();
                            self.dont_send = false;
                            self.last_heartbeat_nonce = None;
                            let result = self.replay(interconnect, replayed).await;
                            #[cfg(feature = "panecord-require-dave")]
                            {
                                self.missed_heartbeats = 0;
                            }
                            next_sink_wants = Instant::now();
                            match result {
                                Ok(()) => {},
                                Err(e) => {
                                    ws_error = true;
                                    should_reconnect = ws_error_is_not_final(&e);
                                    needs_new_session = true;
                                    ws_reason = Some((&e).into());
                                }
                            }
                        },
                        Ok(WsMessage::ReplaceInterconnect(i)) => {
                            *interconnect = i;
                        },
                        Ok(WsMessage::SetKeepalive(keepalive)) => {
                            self.heartbeat_interval = Duration::from_secs_f64(keepalive / 1000.0);
                            next_heartbeat = self.next_heartbeat();
                        },
                        Ok(WsMessage::Speaking(is_speaking)) => {
                            #[cfg(feature = "panecord-require-dave")]
                            if self.ws_client.camera().is_some_and(|camera| camera.publishes_screen()) {
                                // The publisher's op 5 is sent with its active op 12 below.
                                continue;
                            }
                            if self.speaking.contains(SpeakingState::MICROPHONE) != is_speaking && !self.dont_send {
                                self.speaking.set(SpeakingState::MICROPHONE, is_speaking);
                                info!("Changing to {:?}", self.speaking);

                                let ssu_status = self.ws_client
                                    .send_json(&GatewayEvent::from(Speaking {
                                        delay: Some(0),
                                        speaking: self.speaking,
                                        ssrc: self.ssrc,
                                        user_id: None,
                                    }))
                                    .await;

                                ws_error |= match ssu_status {
                                    Err(e) => {
                                        should_reconnect = ws_error_is_not_final(&e);
                                        ws_reason = Some((&e).into());
                                        true
                                    },
                                    _ => false,
                                }
                            }
                        },
                        #[cfg(feature = "panecord-require-dave")]
                        Ok(WsMessage::Camera) => {
                            let camera = self.ws_client.camera().cloned().filter(|_| !self.dont_send);
                            if let Some(camera) = camera {
                                if let Err(e) = self.send_camera_announcement(&camera).await {
                                    should_reconnect = ws_error_is_not_final(&e);
                                    ws_reason = Some((&e).into());
                                    ws_error = true;
                                }
                            }
                        },
                        Ok(WsMessage::Deliver(msg)) => {
                            ws_error |= match self.process_ws(interconnect, msg).await {
                                Err(e) => {
                                    should_reconnect = ws_error_is_not_final(&e);
                                    needs_new_session = true;
                                    ws_reason = Some((&e).into());
                                    true
                                }
                                _ => false,
                            }
                        },
                        Err(flume::RecvError::Disconnected) => {
                            break;
                        },
                    }
                }
                // Deliver events buffered during Identify before new socket reads.
                // Otherwise a newer disconnect can be followed by an older SSRC binding.
                ws_msg = self.ws_client.recv_event_no_timeout(), if !self.dont_send && self.rx.is_empty() => {
                    ws_error = match ws_msg {
                        Err(e) => {
                            should_reconnect = ws_error_is_not_final(&e);
                            ws_reason = Some((&e).into());
                            true
                        },
                        Ok(Some(msg)) => {
                            match self.process_ws(interconnect, msg).await {
                                Err(e) => {
                                    should_reconnect = ws_error_is_not_final(&e);
                                    needs_new_session = true;
                                    ws_reason = Some((&e).into());
                                    true
                                },
                                _ => false
                            }
                        },
                        _ => false,
                    };
                }
                // This branch is disabled for callers without camera transport.
                () = sleep_until(next_sink_wants), if camera_receives && !self.dont_send => {
                    #[cfg(feature = "panecord-require-dave")]
                    if let Err(e) = self.subscribe_to_video().await {
                        ws_error = true;
                        should_reconnect = ws_error_is_not_final(&e);
                        ws_reason = Some((&e).into());
                    }
                    next_sink_wants = Instant::now() + SINK_WANTS_INTERVAL;
                }
            }

            if ws_error {
                self.dont_send = true;
                #[cfg(feature = "panecord-require-dave")]
                if let Some(camera) = self.ws_client.camera() {
                    camera.pause(true);
                }

                if should_reconnect {
                    if needs_new_session {
                        // The sequence already includes the event whose reply failed.
                        drop(interconnect.core.send(CoreMessage::FullReconnect));
                        break;
                    }
                    drop(interconnect.core.send(CoreMessage::Reconnect));
                } else {
                    drop(interconnect.core.send(CoreMessage::SignalWsClosure(
                        self.attempt_idx,
                        self.info.clone(),
                        ws_reason,
                    )));
                    break;
                }
            }
        }
    }

    fn next_heartbeat(&self) -> Instant {
        Instant::now() + self.heartbeat_interval
    }

    async fn send_heartbeat(&mut self) -> Result<(), WsError> {
        if self.dont_send {
            return Ok(());
        }
        #[cfg(feature = "panecord-require-dave")]
        if self.ws_client.2.is_some() && self.last_heartbeat_nonce.is_some() {
            self.missed_heartbeats += 1;
            if self.missed_heartbeats >= 2 {
                return Err(WsError::WsClosed(None));
            }
        }
        // Discord have suddenly, mysteriously, started rejecting
        // ints-as-strings. Keep JS happy here, I suppose...
        const JS_MAX_INT: u64 = (1u64 << 53) - 1;
        let nonce_range =
            Uniform::new(0, JS_MAX_INT).expect("uniform range is finite and nonempty");
        let nonce = rand::rng().sample(nonce_range);
        self.last_heartbeat_nonce = Some(nonce);
        #[cfg(feature = "panecord-require-dave")]
        {
            self.last_heartbeat_sent = Some(Instant::now());
        }

        trace!("Sent heartbeat {:?}", self.speaking);

        #[cfg(feature = "panecord-require-dave")]
        if let Some(seq) = &self.ws_client.2 {
            let payload =
                serde_json::json!({"op":3,"d":{"t":nonce,"seq_ack":seq.load(Ordering::Acquire)}});
            return self.ws_client.send_value(&payload).await;
        }
        self.ws_client
            .send_json(&GatewayEvent::from(Heartbeat { nonce }))
            .await
    }

    async fn replay(
        &mut self,
        interconnect: &Interconnect,
        replayed: Vec<GatewayEvent>,
    ) -> Result<(), WsError> {
        for event in replayed {
            self.process_ws(interconnect, event).await?;
        }
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = self.ws_client.camera().cloned() {
            if camera.publishes_screen() {
                camera.pause(false);
                self.send_camera_announcement(&camera).await?;
            } else {
                self.send_camera_announcement(&camera).await?;
                camera.pause(false);
            }
        }
        Ok(())
    }

    #[cfg(feature = "panecord-require-dave")]
    async fn subscribe_to_video(&mut self) -> Result<(), WsError> {
        self.ws_client
            .send_value(&serde_json::json!({"op":15,"d":{"any":100}}))
            .await
    }

    #[cfg(feature = "panecord-require-dave")]
    fn refresh_dave_stats(&self, camera: &crate::driver::camera::CameraMedia) {
        let protocol = self.dave_protocol_version.load(Ordering::Acquire);
        if protocol == 0 || !self.dave_pending_transitions.is_empty() {
            camera.clear_dave();
            return;
        }
        let session = self.dave_session.read().unwrap();
        let code = session
            .as_ref()
            .filter(|session| session.is_ready())
            .and_then(davey::DaveSession::voice_privacy_code);
        camera.record_dave(protocol, code);
    }

    #[cfg(feature = "panecord-require-dave")]
    async fn send_camera_announcement(
        &mut self,
        camera: &crate::driver::camera::CameraMedia,
    ) -> Result<(), WsError> {
        let data = camera.announcement(
            camera.announcing() && (!camera.publishes_screen() || camera.can_announce()),
        );
        let published = data["d"]["video_ssrc"].as_u64().unwrap_or(0) != 0;
        if published && camera.publishes_screen() {
            self.ws_client
                .send_value(&serde_json::json!({
                    "op": 5,
                    "d": {
                        "delay": 0,
                        "speaking": SpeakingState::SOUNDSHARE.bits(),
                        "ssrc": self.ssrc,
                    },
                }))
                .await?;
        }
        self.ws_client.send_value(&data).await?;
        camera.record_announcement(published);
        Ok(())
    }

    async fn process_ws(
        &mut self,
        interconnect: &Interconnect,
        value: GatewayEvent,
    ) -> Result<(), WsError> {
        #[cfg(feature = "panecord-require-dave")]
        let transition_camera = if matches!(
            &value,
            GatewayEvent::DavePrepareTransition(_)
                | GatewayEvent::DaveExecuteTransition(_)
                | GatewayEvent::DavePrepareEpoch(_)
                | GatewayEvent::DaveMlsAnnounceCommitTransition(_)
                | GatewayEvent::DaveMlsWelcome(_)
        ) {
            self.ws_client.camera().cloned()
        } else {
            None
        };
        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = &transition_camera {
            camera.transition(true);
            camera.clear_dave();
        }
        match value {
            GatewayEvent::Speaking(ev) => {
                #[cfg(feature = "receive")]
                if let Some(user_id) = ev.user_id.filter(|&user| user != self.info.user_id.into()) {
                    self.ssrc_signalling.bind(user_id, ev.ssrc);
                }

                drop(interconnect.events.send(EventMessage::FireCoreEvent(
                    CoreContext::SpeakingStateUpdate(ev),
                )));
            },
            GatewayEvent::ClientConnect(ev) => {
                #[cfg(all(feature = "receive", feature = "panecord-require-dave"))]
                if ev.user_id != self.info.user_id.into() {
                    self.ssrc_signalling.bind(ev.user_id, ev.audio_ssrc);
                }
                #[cfg(not(all(feature = "receive", feature = "panecord-require-dave")))]
                debug!("Received discontinued ClientConnect: {:?}", ev);
            },
            GatewayEvent::ClientDisconnect(ev) => {
                #[cfg(feature = "receive")]
                self.ssrc_signalling.unbind(ev.user_id);

                self.recognized_user_ids.remove(&ev.user_id);

                drop(interconnect.events.send(EventMessage::FireCoreEvent(
                    CoreContext::ClientDisconnect(ev),
                )));
            },
            GatewayEvent::ClientsConnect(ev) => {
                self.recognized_user_ids.extend(&ev.user_ids);
            },
            GatewayEvent::HeartbeatAck(ev) => {
                if let Some(nonce) = self.last_heartbeat_nonce {
                    if ev.nonce == nonce {
                        self.last_heartbeat_nonce = None;
                        #[cfg(feature = "panecord-require-dave")]
                        {
                            self.missed_heartbeats = 0;
                            if let (Some(sent), Some(camera)) =
                                (self.last_heartbeat_sent.take(), self.ws_client.1.as_ref())
                            {
                                camera.record_heartbeat_rtt(sent.elapsed());
                                self.refresh_dave_stats(camera);
                            }
                        }
                        trace!("Heartbeat ACK received.");
                    } else {
                        warn!(
                            "Heartbeat nonce mismatch! Expected {}, saw {}.",
                            nonce, ev.nonce
                        );
                    }
                }
            },
            GatewayEvent::DavePrepareTransition(ev) => {
                #[cfg(feature = "panecord-require-dave")]
                if !crate::driver::dave_version_supported(ev.protocol_version) {
                    self.dave_protocol_version.store(0, Ordering::Release);
                    self.dave_pending_transitions.clear();
                    return Err(WsError::DaveRequired);
                }
                self.dave_pending_transitions
                    .insert(ev.transition_id, ev.protocol_version);

                if ev.transition_id == 0 {
                    self.execute_dave_transition(ev.transition_id);
                } else if ev.protocol_version == 0 {
                    #[cfg(not(feature = "panecord-require-dave"))]
                    if let Some(ref mut dave_session) = *self.dave_session.write().unwrap() {
                        dave_session.set_passthrough_mode(true, Some(120));
                    }

                    self.ws_client
                        .send_json(&GatewayEvent::from(DaveTransitionReady {
                            transition_id: ev.transition_id,
                            protocol_version: ev.protocol_version,
                        }))
                        .await?;
                }
            },
            GatewayEvent::DaveExecuteTransition(ev) => {
                self.execute_dave_transition(ev.transition_id);
            },
            GatewayEvent::DavePrepareEpoch(ev) => {
                #[cfg(feature = "panecord-require-dave")]
                if !crate::driver::dave_version_supported(ev.protocol_version) {
                    self.dave_protocol_version.store(0, Ordering::Release);
                    self.dave_pending_transitions.clear();
                    return Err(WsError::DaveRequired);
                }
                if ev.epoch == 1 {
                    self.dave_protocol_version
                        .store(ev.protocol_version, Ordering::Relaxed);
                    match self.reinit_dave_session().await {
                        Err(DaveReinitError::Ws(e)) => return Err(e),
                        Err(e) => {
                            warn!(error = ?e, "failed to reinitialize DAVE session");
                            #[cfg(feature = "panecord-require-dave")]
                            {
                                self.dave_protocol_version.store(0, Ordering::Release);
                                return Err(WsError::DaveRequired);
                            }
                        },
                        _ => {},
                    }
                }
            },
            GatewayEvent::DaveMlsExternalSender(ev) => {
                if let Some(ref mut dave_session) = *self.dave_session.write().unwrap() {
                    if let Err(e) = dave_session.set_external_sender(&ev.external_sender) {
                        warn!(error = ?e, "error setting MLS external sender");
                    }
                }
            },
            GatewayEvent::DaveMlsProposals(ev) => {
                let operation_type = match ev.operation_type {
                    DaveMlsProposalsOperationType::Append => davey::ProposalsOperationType::APPEND,
                    DaveMlsProposalsOperationType::Revoke => davey::ProposalsOperationType::REVOKE,
                };
                let result = if let Some(ref mut dave_session) = *self.dave_session.write().unwrap()
                {
                    match dave_session.process_proposals(
                        operation_type,
                        &ev.proposals,
                        Some(
                            &self
                                .recognized_user_ids
                                .iter()
                                .map(|u| u.0)
                                .collect::<Vec<_>>(),
                        ),
                    ) {
                        Ok(result) => result,
                        Err(e) => {
                            warn!(error = ?e, "error processing MLS proposals");
                            None
                        },
                    }
                } else {
                    None
                };

                if let Some(commit_welcome) = result {
                    self.ws_client
                        .send_binary(&GatewayEvent::from(DaveMlsCommitWelcome {
                            commit: commit_welcome.commit,
                            welcome: commit_welcome.welcome,
                        }))
                        .await?;
                }
            },
            GatewayEvent::DaveMlsAnnounceCommitTransition(ev) => {
                match self.dave_process_commit(&ev.commit_message) {
                    Some(Ok(())) if ev.transition_id != 0 => {
                        let protocol_version = self.dave_protocol_version.load(Ordering::Relaxed);

                        self.dave_pending_transitions
                            .insert(ev.transition_id, protocol_version);
                        self.ws_client
                            .send_json(&GatewayEvent::from(DaveTransitionReady {
                                transition_id: ev.transition_id,
                                protocol_version,
                            }))
                            .await?;
                    },
                    Some(Err(e)) => {
                        warn!("MLS commit errored: {e:?}");
                        self.recover_dave(ev.transition_id).await?;
                    },
                    Some(Ok(())) | None => {},
                }
            },
            GatewayEvent::DaveMlsWelcome(ev) => match self.dave_process_welcome(&ev.welcome) {
                Some(Ok(())) if ev.transition_id != 0 => {
                    let protocol_version = self.dave_protocol_version.load(Ordering::Relaxed);

                    self.dave_pending_transitions
                        .insert(ev.transition_id, protocol_version);
                    self.ws_client
                        .send_json(&GatewayEvent::from(DaveTransitionReady {
                            transition_id: ev.transition_id,
                            protocol_version,
                        }))
                        .await?;
                },

                Some(Err(e)) => {
                    warn!("MLS welcome errored: {e:?}");
                    self.recover_dave(ev.transition_id).await?;
                },
                Some(Ok(())) | None => {},
            },
            other => {
                trace!("Received other websocket data: {:?}", other);
            },
        }

        #[cfg(feature = "panecord-require-dave")]
        if let Some(camera) = transition_camera {
            camera.transition(!self.dave_pending_transitions.is_empty());
            // Report the DAVE state at the moment it changes, not at the
            // next heartbeat ACK: while a transition is pending or no
            // protocol is negotiated the previous group's facts are gone,
            // and a completed transition publishes the new group at once.
            self.refresh_dave_stats(&camera);
            if camera.announcing() && camera.can_announce() {
                self.send_camera_announcement(&camera).await?;
            }
        }
        Ok(())
    }

    fn dave_process_commit(
        &mut self,
        commit_message: &[u8],
    ) -> Option<Result<(), davey::errors::ProcessCommitError>> {
        let mut dave_session_lock = self.dave_session.write().unwrap();
        let dave_session = (*dave_session_lock).as_mut()?;

        Some(dave_session.process_commit(commit_message))
    }

    fn dave_process_welcome(
        &mut self,
        welcome: &[u8],
    ) -> Option<Result<(), davey::errors::ProcessWelcomeError>> {
        let mut dave_session_lock = self.dave_session.write().unwrap();
        let dave_session = (*dave_session_lock).as_mut()?;

        Some(dave_session.process_welcome(welcome))
    }

    async fn recover_dave(&mut self, transition_id: u16) -> Result<(), WsError> {
        self.dave_pending_transitions.clear();
        self.ws_client
            .send_json(&GatewayEvent::from(DaveMlsInvalidCommitWelcome {
                transition_id,
            }))
            .await?;
        match self.reinit_dave_session().await {
            Err(DaveReinitError::Ws(e)) => return Err(e),
            Err(e) => {
                warn!(error = ?e, "failed to reinitialize DAVE session");
                #[cfg(feature = "panecord-require-dave")]
                {
                    self.dave_protocol_version.store(0, Ordering::Release);
                    return Err(WsError::DaveRequired);
                }
            },
            Ok(()) => {},
        }
        Ok(())
    }

    async fn reinit_dave_session(&mut self) -> Result<(), DaveReinitError> {
        let protocol_version = self.dave_protocol_version.load(Ordering::Relaxed);

        if let Some(dave_protocol_version) = NonZeroU16::new(protocol_version) {
            let user_id = self.info.user_id.0.into();
            let channel_id = self.info.channel_id.0.into();

            let key_package =
                if let Some(ref mut dave_session) = *self.dave_session.write().unwrap() {
                    dave_session.reinit(dave_protocol_version, user_id, channel_id, None)?;
                    dave_session.create_key_package()?
                } else {
                    let mut dave_session =
                        davey::DaveSession::new(dave_protocol_version, user_id, channel_id, None)?;
                    let key_package = dave_session.create_key_package()?;

                    *self.dave_session.write().unwrap() = Some(dave_session);

                    key_package
                };

            self.ws_client
                .send_binary(&GatewayEvent::DaveMlsKeyPackage(DaveMlsKeyPackage {
                    key_package,
                }))
                .await?;
        } else if let Some(ref mut dave_session) = *self.dave_session.write().unwrap() {
            dave_session.reset()?;
            #[cfg(not(feature = "panecord-require-dave"))]
            dave_session.set_passthrough_mode(true, Some(10));
        }

        Ok(())
    }

    fn execute_dave_transition(&mut self, transition_id: u16) {
        let Some(new_version) = self.dave_pending_transitions.get(&transition_id).copied() else {
            warn!("Received DaveExecuteTransition for unknown transition ID {transition_id}");
            return;
        };
        #[cfg(feature = "panecord-require-dave")]
        if !crate::driver::dave_version_supported(new_version) {
            self.dave_protocol_version.store(0, Ordering::Release);
            self.dave_pending_transitions.clear();
            return;
        }
        #[cfg(not(feature = "panecord-require-dave"))]
        let old_version = self.dave_protocol_version.load(Ordering::Relaxed);

        self.dave_protocol_version
            .store(new_version, Ordering::Relaxed);

        // Upgraded from transport-only encryption
        #[cfg(not(feature = "panecord-require-dave"))]
        if transition_id > 0 && old_version == 0 && new_version != 0 {
            if let Some(ref mut dave_session) = *self.dave_session.write().unwrap() {
                dave_session.set_passthrough_mode(true, Some(10));
            }
        }

        self.dave_pending_transitions.remove(&transition_id);
    }
}

#[instrument(skip(interconnect, aux))]
pub(crate) async fn runner(mut interconnect: Interconnect, mut aux: AuxNetwork) {
    trace!("WS thread started.");
    aux.run(&mut interconnect).await;
    trace!("WS thread finished.");
}

fn ws_error_is_not_final(err: &WsError) -> bool {
    match err {
        #[cfg(feature = "panecord-require-dave")]
        WsError::DaveRequired
        | WsError::UnsupportedVideoCodec
        | WsError::Binary(_)
        | WsError::Json(_) => false,
        #[cfg(feature = "tungstenite")]
        WsError::WsClosed(Some(frame)) => match frame.code {
            CloseCode::Library(l) => {
                if let Some(code) = VoiceCloseCode::from_u16(l) {
                    code.should_resume()
                } else {
                    true
                }
            },
            _ => true,
        },
        #[cfg(feature = "tws")]
        WsError::WsClosed(Some(code)) => match (*code).into() {
            code @ 4000..=4999_u16 => {
                if let Some(code) = VoiceCloseCode::from_u16(code) {
                    code.should_resume()
                } else {
                    true
                }
            },
            _ => true,
        },
        e => {
            debug!("Error sending/receiving ws {:?}.", e);
            true
        },
    }
}

#[cfg(all(test, feature = "panecord-require-dave", feature = "tungstenite"))]
mod soundshare_tests;

#[cfg(all(test, feature = "panecord-require-dave"))]
mod panecord_tests {
    #[test]
    fn policy_rejection_is_terminal_not_a_resume_request() {
        assert!(!super::ws_error_is_not_final(
            &crate::ws::Error::DaveRequired
        ));
    }
}
