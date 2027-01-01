use super::{ConnectionInfo, State, VoiceCoordinator, VoiceRuntime, id, invalid};
use crate::{CoreError, rt};
use pc_gateway::{StreamCommand, StreamTarget, VoiceCommand};
use pc_model::locks::LockRecover;
use pc_voice::{
    Secret,
    runtime::{PCM_SAMPLES_PER_FRAME, ReceivedUserPcm, Status},
};
use serde_json::Value;
use std::{num::NonZeroU64, sync::Arc, time::Duration};
use tokio::{sync::mpsc, task::JoinHandle};

type Commands = mpsc::Sender<Vec<VoiceCommand>>;
const SIGNAL_TIMEOUT: Duration = Duration::from_secs(25);
/// How long a stop waits for room in the gateway command queue. Local
/// capture is already stopped by then; past this bound the pending stop
/// task is dropped and the local session ends, with the server state
/// reported as unknown instead of waiting forever.
const STOP_QUEUE_TIMEOUT: Duration = Duration::from_secs(5);
const STOP_UNCONFIRMED: &str =
    "Discord did not confirm stopping the screen share. Rejoin the call to share again.";
const MAX_PCM_TICKS_PER_READ: usize = 4;
/// Safe upper bound on simultaneous Go Live viewer sessions (hardware decoders + RTC legs).
pub(super) const MAX_SCREEN_VIEWERS: usize = 4;

/// One active Go Live viewer session within the current call generation.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceScreenViewer {
    pub user_id: u64,
    pub watch_serial: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceScreenState {
    pub sharing: bool,
    pub ready: bool,
    pub watching: Option<u64>,
    pub error: Option<String>,
    /// Identifies this watch within the call generation, including during setup.
    #[uniffi(default = None)]
    pub watch_serial: Option<u64>,
    /// Identifies this publication within the call generation, including during setup.
    #[uniffi(default = None)]
    pub publish_serial: Option<u64>,
    /// The publisher audio transport epoch when system audio can be sent.
    #[uniffi(default = None)]
    pub publish_audio_epoch: Option<u64>,
    /// The publisher has stopped locally and its Gateway stop is still pending.
    #[uniffi(default = false)]
    pub publish_closing: bool,
    /// All active (non-closing) viewer sessions in start order.
    #[uniffi(default = [])]
    pub watchers: Vec<VoiceScreenViewer>,
}

#[derive(Default)]
pub(super) struct ScreenSessions {
    outgoing: Option<Session>,
    viewers: Vec<Session>,
    next: u64,
    reported_ready: Option<u64>,
    error: Option<&'static str>,
    /// What the next published stream announces. `None` keeps the default screen profile.
    pub(super) quality: Option<pc_voice::VideoQuality>,
}

/// The size, rate and bitrate a Go Live stream announces to Discord. The sender encodes at
/// or below this bound.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceScreenQuality {
    pub width: u32,
    pub height: u32,
    pub framerate: u32,
    pub bitrate: u32,
}

impl VoiceScreenQuality {
    /// Rejects sizes and rates no encoder or Discord accepts. Width and height stay within 4K.
    pub(super) fn validated(self) -> Option<pc_voice::VideoQuality> {
        let size_ok = (2..=3840).contains(&self.width) && (2..=2160).contains(&self.height);
        let rate_ok = (1..=60).contains(&self.framerate);
        let bitrate_ok = (100_000..=20_000_000).contains(&self.bitrate);
        (size_ok && rate_ok && bitrate_ok).then_some(pc_voice::VideoQuality {
            width: self.width,
            height: self.height,
            framerate: self.framerate,
            bitrate: self.bitrate,
        })
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Active,
    SendingStop,
    AwaitingDelete,
}

struct Session {
    serial: u64,
    target: StreamTarget,
    key: String,
    commands: Commands,
    rtc: Option<(u64, u64)>,
    server: Option<(String, Secret)>,
    task: Option<JoinHandle<()>>,
    timeout: Option<JoinHandle<()>>,
    runtime: Option<VoiceRuntime>,
    phase: Phase,
}

impl Session {
    fn cancel_media(&mut self) {
        if let Some(task) = self.task.take() {
            task.abort();
        }
        if let Some(timeout) = self.timeout.take() {
            timeout.abort();
        }
        self.runtime = None;
        self.server = None;
    }

    fn ready(&self) -> bool {
        self.runtime
            .as_ref()
            .is_some_and(|runtime| runtime.camera_status().1)
    }

    fn stop_command(&self) -> VoiceCommand {
        StreamCommand::Stop(self.target).into()
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.cancel_media();
    }
}

impl ScreenSessions {
    pub(super) fn first_ready(&mut self, serial: Option<u64>) -> bool {
        let Some(serial) = serial else {
            return false;
        };
        self.reported_ready.replace(serial) != Some(serial)
    }

    pub(super) fn snapshot(&self, voice_ready: bool) -> VoiceScreenState {
        let outgoing = self.active(true);
        let watchers: Vec<VoiceScreenViewer> = self
            .viewers
            .iter()
            .filter(|session| session.phase == Phase::Active)
            .map(|session| VoiceScreenViewer {
                user_id: session.target.owner.get(),
                watch_serial: session.serial,
            })
            .collect();
        let first_viewer = watchers.first();
        VoiceScreenState {
            sharing: outgoing.is_some(),
            ready: outgoing.is_some_and(Session::ready),
            watching: first_viewer.map(|viewer| viewer.user_id),
            error: self.error.map(str::to_owned),
            watch_serial: first_viewer.map(|viewer| viewer.watch_serial),
            publish_serial: outgoing.map(|session| session.serial),
            publish_audio_epoch: outgoing
                .filter(|_| voice_ready)
                .and_then(|session| session.runtime.as_ref())
                .and_then(VoiceRuntime::screen_audio_epoch),
            publish_closing: self
                .outgoing
                .as_ref()
                .is_some_and(|session| session.phase != Phase::Active),
            watchers,
        }
    }

    fn attempt(&mut self, publish: bool, serial: u64, phase: Phase) -> Option<&mut Session> {
        if publish {
            self.outgoing
                .as_mut()
                .filter(|session| session.serial == serial && session.phase == phase)
        } else {
            self.viewers
                .iter_mut()
                .find(|session| session.serial == serial && session.phase == phase)
        }
    }

    fn active(&self, publish: bool) -> Option<&Session> {
        if publish {
            self.outgoing
                .as_ref()
                .filter(|session| session.phase == Phase::Active)
        } else {
            self.viewers
                .iter()
                .find(|session| session.phase == Phase::Active)
        }
    }

    pub(super) fn advertised(&self) -> bool {
        self.active(true)
            .is_some_and(|session| session.rtc.is_some())
    }

    pub(super) fn watching(&self, user: u64) -> bool {
        self.viewers
            .iter()
            .any(|session| session.phase == Phase::Active && session.target.owner.get() == user)
    }

    pub(super) fn stops(&self) -> impl Iterator<Item = VoiceCommand> + '_ {
        self.outgoing
            .iter()
            .chain(self.viewers.iter())
            .filter(|session| session.phase != Phase::AwaitingDelete)
            .map(Session::stop_command)
    }

    pub(super) fn send(&mut self, publish_serial: u64, data: &[u8]) -> Result<u32, CoreError> {
        let Some(runtime) = self
            .outgoing
            .as_mut()
            .filter(|session| session.phase == Phase::Active && session.serial == publish_serial)
            .and_then(|session| session.runtime.as_mut())
        else {
            return Ok(0);
        };
        runtime
            .send_camera(data)
            .map_err(|error| invalid(&format!("Screen frame could not be sent: {error}")))
    }

    pub(super) fn video_control(
        &mut self,
        publish_serial: u64,
    ) -> Option<pc_voice::runtime::VideoControl> {
        self.outgoing
            .as_mut()
            .filter(|session| session.phase == Phase::Active && session.serial == publish_serial)
            .and_then(|session| session.runtime.as_mut())
            .and_then(VoiceRuntime::video_control)
    }

    pub(super) fn request_keyframe(&mut self, user: u64) {
        if let Some(runtime) = self
            .viewers
            .iter_mut()
            .find(|session| session.phase == Phase::Active && session.target.owner.get() == user)
            .and_then(|session| session.runtime.as_mut())
        {
            runtime.request_keyframe(user);
        }
    }

    pub(super) fn drain(&mut self) -> Vec<pc_voice::runtime::ReceivedCameraFrame> {
        let mut frames = Vec::new();
        for session in &mut self.viewers {
            if session.phase != Phase::Active {
                continue;
            }
            let Some(runtime) = session.runtime.as_mut() else {
                continue;
            };
            let owner = session.target.owner.get();
            frames.extend(
                runtime
                    .drain_camera()
                    .into_iter()
                    .filter(|frame| frame.user == owner),
            );
        }
        frames
    }

    pub(super) fn set_pcm_enabled(&mut self, enabled: bool) {
        for session in &mut self.viewers {
            if let Some(runtime) = session.runtime.as_mut() {
                runtime.set_screen_pcm_enabled(enabled);
            }
        }
    }

    pub(super) fn send_pcm(
        &self,
        publish_serial: u64,
        audio_epoch: u64,
        samples: &[i16],
    ) -> Result<(), CoreError> {
        let publisher = self
            .active(true)
            .filter(|session| session.serial == publish_serial)
            .ok_or_else(|| invalid("Screen publication is inactive"))?;
        let runtime = publisher
            .runtime
            .as_ref()
            .ok_or_else(|| invalid("Screen publication is not ready"))?;
        runtime
            .send_screen_pcm(audio_epoch, samples)
            .map_err(|_| invalid("Screen audio queue unavailable"))
    }

    /// The viewer runtime's PCM activity signal, for waits that block on the
    /// next playout tick instead of polling. `None` until the viewer connects.
    pub(super) fn pcm_activity(&mut self, watch_serial: u64) -> Option<Arc<tokio::sync::Notify>> {
        let viewer = self.attempt(false, watch_serial, Phase::Active)?;
        viewer
            .runtime
            .as_ref()
            .map(|runtime| runtime.pcm_activity())
    }

    pub(super) fn receive_pcm(&mut self, watch_serial: u64) -> Vec<i16> {
        let Some(viewer) = self.attempt(false, watch_serial, Phase::Active) else {
            return Vec::new();
        };
        let Some(runtime) = viewer
            .runtime
            .as_mut()
            .filter(|runtime| runtime.status() == Status::Connected)
        else {
            return Vec::new();
        };
        collect_owner_pcm(
            viewer.target.owner.get(),
            std::iter::from_fn(|| runtime.try_receive_pcm_per_user()),
        )
    }
}

fn collect_owner_pcm(owner: u64, ticks: impl Iterator<Item = Vec<ReceivedUserPcm>>) -> Vec<i16> {
    let mut samples = Vec::new();
    for tick in ticks.take(MAX_PCM_TICKS_PER_READ) {
        if let Some(mut frame) = tick.into_iter().find(|frame| frame.user_id == owner) {
            frame.samples.resize(PCM_SAMPLES_PER_FRAME, 0);
            samples.append(&mut frame.samples);
        }
    }
    samples
}

fn target(guild: Option<u64>, channel: u64, owner: u64) -> Result<StreamTarget, CoreError> {
    Ok(StreamTarget {
        guild: guild.and_then(NonZeroU64::new),
        channel: NonZeroU64::new(channel).ok_or_else(|| invalid("Invalid voice channel"))?,
        owner: NonZeroU64::new(owner).ok_or_else(|| invalid("Invalid streamer"))?,
    })
}

impl VoiceCoordinator {
    pub(super) fn begin_screen(
        self: &Arc<Self>,
        generation: u64,
        user_to_watch: Option<u64>,
        video_grant: Option<u64>,
        commands: &Commands,
        account: &pc_account::AccountState,
    ) -> Result<(), CoreError> {
        let mut state = self.state.lock_recover();
        let Some((guild, channel, user)) = state.target.filter(|_| generation == state.generation)
        else {
            return Err(invalid("Voice session is inactive"));
        };
        if user_to_watch == Some(user) {
            return Err(invalid("Cannot watch your own screen share"));
        }
        let publish = user_to_watch.is_none();
        if publish && (video_grant.is_none() || state.video_grant() != video_grant) {
            return Err(invalid("Video permission unavailable"));
        }
        let target = target(guild, channel, user_to_watch.unwrap_or(user))?;
        if !publish && !can_watch(account, target) {
            return Err(invalid("That user is not sharing in your voice channel"));
        }
        if state.session.is_none() || !state.voice_ready() {
            return Err(invalid("Voice session is not ready"));
        }
        self.start_screen_locked(&mut state, publish, target, commands)
    }

    fn start_screen_locked(
        self: &Arc<Self>,
        state: &mut State,
        publish: bool,
        target: StreamTarget,
        commands: &Commands,
    ) -> Result<(), CoreError> {
        if publish {
            if let Some(session) = &state.screen.outgoing {
                if session.phase != Phase::Active {
                    return Err(invalid("The previous screen share is still closing"));
                }
                return if session.target == target {
                    Ok(())
                } else {
                    Err(invalid("Already sharing another screen"))
                };
            }
        } else {
            if let Some(session) = state
                .screen
                .viewers
                .iter()
                .find(|session| session.target == target)
            {
                if session.phase != Phase::Active {
                    return Err(invalid("The previous screen share is still closing"));
                }
                return Ok(());
            }
            if state.screen.viewers.len() >= MAX_SCREEN_VIEWERS {
                return Err(invalid("Maximum number of watched screen shares reached"));
            }
        }
        let permit = commands
            .try_reserve()
            .map_err(|_| invalid("Voice command queue unavailable"))?;
        let generation = state.generation;
        let serial = state.screen.next.wrapping_add(1);
        state.screen.next = serial;
        state.screen.error = None;
        let coordinator = Arc::downgrade(self);
        let session = Session {
            serial,
            target,
            key: target.key(),
            commands: commands.clone(),
            rtc: None,
            server: None,
            task: None,
            runtime: None,
            phase: Phase::Active,
            timeout: Some(rt().spawn(async move {
                tokio::time::sleep(SIGNAL_TIMEOUT).await;
                let Some(owner) = coordinator.upgrade() else {
                    return;
                };
                let mut state = owner.state.lock_recover();
                if state.generation != generation {
                    return;
                }
                let Some(session) = state.screen.attempt(publish, serial, Phase::Active) else {
                    return;
                };
                session.timeout = None;
                if session.runtime.is_none() {
                    owner.stop_screen_serial_locked(
                        &mut state,
                        publish,
                        serial,
                        Some("Screen share connection timed out"),
                    );
                }
            })),
        };
        if publish {
            state.screen.outgoing = Some(session);
        } else {
            state.screen.viewers.push(session);
        }
        let command = if publish {
            StreamCommand::Start(target)
        } else {
            StreamCommand::Watch(target)
        };
        // The permit reserves capacity. Record before handing the batch to the
        // writer so a very fast socket cannot report a write before enqueue.
        if let Some(diag) = &self.session_diagnostics {
            diag.record_event(crate::diagnostics::DiagEvent {
                rel_ms: 0,
                phase: "go_live",
                attempt: None,
                transport: "",
                status: None,
                close: "",
                queue_len: commands.max_capacity() - commands.capacity(),
                outcome: if publish {
                    "start_queued"
                } else {
                    "watch_queued"
                },
            });
        }
        permit.send(vec![command.into()]);
        Ok(())
    }

    pub(super) fn stop_screen_locked(
        self: &Arc<Self>,
        state: &mut State,
        publish: bool,
        error: Option<&'static str>,
    ) {
        if publish {
            let Some(serial) = state
                .screen
                .outgoing
                .as_ref()
                .filter(|session| session.phase == Phase::Active)
                .map(|session| session.serial)
            else {
                return;
            };
            self.stop_screen_serial_locked(state, true, serial, error);
            return;
        }
        let serials: Vec<u64> = state
            .screen
            .viewers
            .iter()
            .filter(|session| session.phase == Phase::Active)
            .map(|session| session.serial)
            .collect();
        for serial in serials {
            self.stop_screen_serial_locked(state, false, serial, error);
        }
    }

    pub(super) fn stop_screen_viewer_locked(
        self: &Arc<Self>,
        state: &mut State,
        owner: u64,
        error: Option<&'static str>,
    ) {
        let Some(serial) = state
            .screen
            .viewers
            .iter()
            .find(|session| session.phase == Phase::Active && session.target.owner.get() == owner)
            .map(|session| session.serial)
        else {
            return;
        };
        self.stop_screen_serial_locked(state, false, serial, error);
    }

    fn stop_screen_serial_locked(
        self: &Arc<Self>,
        state: &mut State,
        publish: bool,
        serial: u64,
        error: Option<&'static str>,
    ) {
        let (generation, commands, command) = {
            let Some(session) = state.screen.attempt(publish, serial, Phase::Active) else {
                return;
            };
            session.cancel_media();
            session.phase = Phase::SendingStop;
            (
                state.generation,
                session.commands.clone(),
                session.stop_command(),
            )
        };
        if let Some(error) = error {
            state.screen.error = Some(error);
        }
        match commands.try_send(vec![command]) {
            Ok(()) => self.screen_stop_sent(state, publish, serial),
            Err(mpsc::error::TrySendError::Closed(_)) => {
                Self::remove_session(&mut state.screen, publish, serial);
                state.screen.error.get_or_insert(STOP_UNCONFIRMED);
            }
            Err(mpsc::error::TrySendError::Full(_)) => {
                let coordinator = Arc::downgrade(self);
                let task = rt().spawn(async move {
                    let permit = tokio::time::timeout(STOP_QUEUE_TIMEOUT, commands.reserve()).await;
                    let Some(owner) = coordinator.upgrade() else {
                        return;
                    };
                    let mut state = owner.state.lock_recover();
                    if state.generation != generation {
                        return;
                    }
                    let Some(session) = state.screen.attempt(publish, serial, Phase::SendingStop)
                    else {
                        return;
                    };
                    session.task = None;
                    match permit {
                        Ok(Ok(permit)) => {
                            permit.send(vec![command]);
                            owner.screen_stop_sent(&mut state, publish, serial);
                        }
                        Ok(Err(_)) | Err(_) => {
                            Self::remove_session(&mut state.screen, publish, serial);
                            state.screen.error.get_or_insert(STOP_UNCONFIRMED);
                        }
                    }
                });
                if let Some(session) = state.screen.attempt(publish, serial, Phase::SendingStop) {
                    session.task = Some(task);
                }
            }
        }
    }

    fn remove_session(screen: &mut ScreenSessions, publish: bool, serial: u64) {
        if publish {
            if screen
                .outgoing
                .as_ref()
                .is_some_and(|session| session.serial == serial)
            {
                screen.outgoing = None;
            }
        } else {
            screen.viewers.retain(|session| session.serial != serial);
        }
    }

    fn screen_stop_sent(self: &Arc<Self>, state: &mut State, publish: bool, serial: u64) {
        if !publish {
            // Discord need not send STREAM_DELETE when this viewer stops watching.
            state
                .screen
                .viewers
                .retain(|session| session.serial != serial);
            return;
        }
        let generation = state.generation;
        let Some(session) = state
            .screen
            .outgoing
            .as_mut()
            .filter(|session| session.serial == serial)
        else {
            return;
        };
        session.phase = Phase::AwaitingDelete;
        // Discord's delete only names the stream key. Reusing the key before it
        // acknowledges the stop could make an old delete end a new publication.
        let coordinator = Arc::downgrade(self);
        session.timeout = Some(rt().spawn(async move {
            tokio::time::sleep(SIGNAL_TIMEOUT).await;
            let Some(owner) = coordinator.upgrade() else {
                return;
            };
            let mut state = owner.state.lock_recover();
            if state.generation == generation
                && state.screen.outgoing.as_ref().is_some_and(|session| {
                    session.serial == serial && session.phase == Phase::AwaitingDelete
                })
            {
                state.screen.error = Some(STOP_UNCONFIRMED);
            }
        }));
    }

    pub(super) fn screen_event(
        self: &Arc<Self>,
        state: &mut State,
        event: &str,
        data: &Value,
        connect: bool,
    ) {
        let Some(key) = data["stream_key"].as_str().filter(|key| key.len() <= 128) else {
            return;
        };
        let (publish, serial) = if let Some(session) = state
            .screen
            .outgoing
            .as_ref()
            .filter(|session| session.key == key)
        {
            (true, session.serial)
        } else if let Some(session) = state
            .screen
            .viewers
            .iter()
            .find(|session| session.key == key)
        {
            (false, session.serial)
        } else {
            return;
        };
        let quality = state.screen.quality;
        let hevc_receive = state.hevc_receive;
        let (is_active, is_pending) = {
            let Some(session) = (if publish {
                state.screen.outgoing.as_mut()
            } else {
                state
                    .screen
                    .viewers
                    .iter_mut()
                    .find(|session| session.serial == serial)
            }) else {
                return;
            };
            (session.phase == Phase::Active, session.runtime.is_none())
        };
        if event == "STREAM_DELETE" {
            Self::remove_session(&mut state.screen, publish, serial);
            if is_active
                && let Some(message) = deletion_error(data)
                    .or(is_pending.then_some("Discord ended the screen share during setup"))
            {
                state.screen.error = Some(message);
            }
            return;
        }
        if !is_active {
            return;
        }
        let (Some((_, _, user)), Some(main_session)) = (state.target, state.session.clone()) else {
            return;
        };
        let (rtc, server) = {
            let Some(session) = state.screen.attempt(publish, serial, Phase::Active) else {
                return;
            };
            if let Err(message) = session.apply_setup(event, data, publish) {
                self.stop_screen_serial_locked(state, publish, serial, Some(message));
                return;
            }
            if !connect || session.task.is_some() || session.runtime.is_some() {
                return;
            }
            let (Some((rtc, _)), Some((endpoint, token))) = (session.rtc, session.server.clone())
            else {
                return;
            };
            (rtc, (endpoint, token))
        };
        let (endpoint, token) = server;
        let generation = state.generation;
        let coordinator = Arc::downgrade(self);
        let quality = if publish { quality } else { None };
        let task = rt().spawn(async move {
            let runtime = VoiceRuntime::connect_screen(
                ConnectionInfo {
                    guild: rtc,
                    // The stream's MLS group is the RTC server ID minus one for both roles.
                    channel: rtc - 1,
                    user,
                    session: main_session,
                    endpoint,
                    token,
                    hevc_receive,
                },
                publish,
                quality,
            )
            .await;
            let mut status = {
                let Some(owner) = coordinator.upgrade() else {
                    return;
                };
                let mut state = owner.state.lock_recover();
                if state.generation != generation {
                    return;
                }
                let deafened = state.output_blocked();
                let Some(session) = state.screen.attempt(publish, serial, Phase::Active) else {
                    return;
                };
                let Ok(mut runtime) = runtime else {
                    session.task = None;
                    owner.stop_screen_serial_locked(
                        &mut state,
                        publish,
                        serial,
                        Some("Could not connect to the screen share"),
                    );
                    return;
                };
                if !publish {
                    runtime.set_screen_pcm_enabled(!deafened);
                }
                let status = runtime.subscribe_status();
                if let Some(timeout) = session.timeout.take() {
                    timeout.abort();
                }
                session.runtime = Some(runtime);
                status
            };
            while !matches!(
                *status.borrow_and_update(),
                Status::Disconnected | Status::Failed
            ) {
                if status.changed().await.is_err() {
                    return;
                }
            }
            let Some(owner) = coordinator.upgrade() else {
                return;
            };
            let mut state = owner.state.lock_recover();
            if state.generation != generation {
                return;
            }
            if let Some(session) = state.screen.attempt(publish, serial, Phase::Active) {
                session.task = None;
                owner.stop_screen_serial_locked(
                    &mut state,
                    publish,
                    serial,
                    Some("Screen share connection closed"),
                );
            }
        });
        if let Some(session) = state.screen.attempt(publish, serial, Phase::Active) {
            session.task = Some(task);
        }
    }
}

impl Session {
    fn apply_setup(
        &mut self,
        event: &str,
        data: &Value,
        publish: bool,
    ) -> Result<(), &'static str> {
        match event {
            "STREAM_CREATE" => {
                let invalid = "Discord sent invalid screen share setup";
                let server = id(data, "rtc_server_id")
                    .filter(|rtc| *rtc > 1)
                    .ok_or(invalid)?;
                let channel = match data.get("rtc_channel_id") {
                    None | Some(Value::Null) if !publish => server,
                    _ => id(data, "rtc_channel_id")
                        .filter(|id| *id != 0)
                        .ok_or(invalid)?,
                };
                if self.rtc.is_some_and(|old| old != (server, channel)) {
                    return Err("Discord replaced the screen share connection");
                }
                self.rtc = Some((server, channel));
            }
            "STREAM_SERVER_UPDATE" => {
                if data.get("endpoint").is_some_and(Value::is_null) {
                    return Err("Discord removed the screen share server");
                }
                let endpoint = data["endpoint"]
                    .as_str()
                    .filter(|value| pc_voice::driver::voice_url(value).is_ok());
                let token = data["token"]
                    .as_str()
                    .filter(|value| !value.is_empty() && value.len() <= 2048);
                let Some((endpoint, token)) = endpoint.zip(token) else {
                    return Err("Discord sent invalid screen share server data");
                };
                if (self.task.is_some() || self.runtime.is_some())
                    && self
                        .server
                        .as_ref()
                        .is_some_and(|(old_endpoint, old_token)| {
                            old_endpoint != endpoint || old_token.expose() != token
                        })
                {
                    return Err("Discord replaced the screen share server");
                }
                self.server = Some((endpoint.into(), Secret::new(token)));
            }
            _ => {}
        }
        Ok(())
    }
}

fn can_watch(account: &pc_account::AccountState, target: StreamTarget) -> bool {
    let channel = target.channel.to_string();
    let guild = target.guild.map(|guild| guild.to_string());
    let owner = target.owner.to_string();
    let key = target.key();
    account.channel_streams(&channel).iter().any(|stream| {
        stream.stream_key == key
            && stream.guild_id == guild
            && stream.user_id.as_deref() == Some(&owner)
    }) || account.voice_states(&channel).iter().any(|participant| {
        // STREAM_CREATE answers a request to watch. That somebody shares is known from the voice
        // state before it, in a private call too.
        participant.guild_id == guild && participant.user_id == owner && participant.self_stream
    })
}

fn deletion_error(data: &Value) -> Option<&'static str> {
    match data["reason"].as_str() {
        None | Some("user_requested" | "stream_ended") => None,
        Some("stream_full") => Some("Discord reported that the screen share is full"),
        Some("unauthorized") => Some("Discord refused access to the screen share"),
        Some(_) => Some("Discord ended the screen share"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn coordinator(guild: Option<u64>) -> Arc<VoiceCoordinator> {
        let voice = Arc::new(VoiceCoordinator::default());
        voice.join(guild, 2, 3);
        voice.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":guild.map(|id| id.to_string()),"channel_id":"2","user_id":"3","session_id":"fixture"}),
            false,
        );
        voice
    }

    fn start(
        voice: &Arc<VoiceCoordinator>,
        publish: bool,
        user: u64,
        sender: &Commands,
    ) -> Result<StreamTarget, CoreError> {
        let mut state = voice.state.lock_recover();
        let (guild, channel, _) = state.target.unwrap();
        let target = target(guild, channel, user).unwrap();
        voice.start_screen_locked(&mut state, publish, target, sender)?;
        Ok(target)
    }

    #[test]
    fn revoked_publication_keeps_watching_even_if_stream_create_arrives_late() {
        let (client, mut commands) = super::super::tests::client_with_session();
        client.join_voice(1, 2).unwrap();
        let sender = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        let share = start(&client.voice, true, 3, &sender).unwrap();
        start(&client.voice, false, 4, &sender).unwrap();
        for _ in 0..3 {
            commands.try_recv().unwrap();
        }
        let before = client.voice_snapshot();
        assert!(before.screen.sharing);
        super::super::access::tests::deny(&client, 1 << 9);
        client.voice.dispatch_inner(
            "STREAM_CREATE",
            &serde_json::json!({"stream_key":share.key()}),
            false,
        );
        let after = client.voice_snapshot();
        assert!(!after.screen.sharing);
        assert!(after.screen.publish_closing);
        assert_eq!(after.screen.watching, Some(4));
        assert_eq!(after.screen.watch_serial, before.screen.watch_serial);
        assert_eq!(after.generation, before.generation);
        assert_eq!(commands.try_recv().unwrap().len(), 1);
        assert!(commands.try_recv().is_err());
    }

    #[test]
    fn start_diagnostics_do_not_count_idempotent_starts_or_duplicate_ready_polls() {
        let diag = crate::diagnostics::Diagnostics::new();
        let voice = Arc::new(VoiceCoordinator::with_diagnostics(diag.clone()));
        voice.join(Some(1), 2, 3);
        let (sender, mut commands) = mpsc::channel(1);
        start(&voice, true, 3, &sender).unwrap();
        start(&voice, true, 3, &sender).unwrap();
        assert_eq!(commands.try_recv().unwrap().len(), 1);
        assert!(commands.try_recv().is_err());
        assert!(!voice.snapshot().screen.ready);
        let log = diag.take();
        assert_eq!(log.matches("start_queued").count(), 1);
        assert!(!log.contains("media_ready"));
        let mut state = voice.state.lock_recover();
        assert!(!state.screen.first_ready(None));
        assert!(state.screen.first_ready(Some(1)));
        assert!(!state.screen.first_ready(Some(1)));
        assert!(state.screen.first_ready(Some(2)));
    }

    #[test]
    fn watch_serial_changes_when_reopening_the_same_owner() {
        let voice = coordinator(Some(1));
        let (sender, mut commands) = mpsc::channel(1);
        start(&voice, false, 4, &sender).unwrap();
        let first = voice.snapshot();
        let first_serial = first.screen.watch_serial.unwrap();
        start(&voice, false, 4, &sender).unwrap();
        assert_eq!(voice.snapshot().screen.watch_serial, Some(first_serial));

        commands.try_recv().unwrap();
        voice.stop_screen_locked(&mut voice.state.lock_recover(), false, None);
        assert_eq!(voice.snapshot().screen.watch_serial, None);

        commands.try_recv().unwrap();
        start(&voice, false, 4, &sender).unwrap();
        let reopened = voice.snapshot();
        assert_eq!(reopened.generation, first.generation);
        assert_eq!(reopened.screen.watching, first.screen.watching);
        let reopened_serial = reopened.screen.watch_serial.unwrap();
        assert_ne!(reopened_serial, first_serial);
        let mut state = voice.state.lock_recover();
        assert!(
            state
                .screen
                .attempt(false, first_serial, Phase::Active)
                .is_none()
        );
        assert!(
            state
                .screen
                .attempt(false, reopened_serial, Phase::Active)
                .is_some()
        );
    }

    #[test]
    fn deafen_mutes_mic_and_viewer_but_keeps_the_publication_alive() {
        rt().block_on(async {
            let (client, mut commands) = super::super::tests::client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            let sender = client
                .lifecycle
                .lock_recover()
                .session
                .as_ref()
                .unwrap()
                .voice_commands
                .clone();
            let publish = start(&client.voice, true, 3, &sender).unwrap();
            let _watch = start(&client.voice, false, 4, &sender).unwrap();
            commands.try_recv().unwrap();
            commands.try_recv().unwrap();
            let serial = client.voice_snapshot().screen.publish_serial.unwrap();

            client.set_voice_controls(false, true).unwrap();
            let batch = commands.try_recv().unwrap();
            assert!(batch[0].self_deaf && !batch[0].self_mute);
            let snapshot = client.voice_snapshot();
            assert!(snapshot.deafened);
            assert!(snapshot.screen.sharing, "deafen must not stop Go Live publication");
            assert_eq!(snapshot.screen.publish_serial, Some(serial));
            assert_eq!(snapshot.screen.watching, Some(4), "the viewer session stays, silenced");
            // The microphone gate is shut.
            assert!(client.submit_voice_pcm(generation, vec![1; 1920]).is_err());
            // Publication audio is not deafened: it reaches the publisher
            // session (which here has no media leg yet, hence "not ready"
            // rather than inactive or muted — the FFI entry stops earlier
            // at the missing main voice leg, so ask the sessions directly).
            let state = client.voice.state.lock_recover();
            let error = state
                .screen
                .send_pcm(
                    serial,
                    1,
                    &vec![0; pc_voice::runtime::PCM_SAMPLES_PER_FRAME],
                )
                .unwrap_err();
            drop(state);
            assert!(
                matches!(&error, CoreError::InvalidState { message } if message == "Screen publication is not ready"),
                "{error:?} (publish target {publish:?})"
            );
            // Screen playback stays silent while deafened.
            assert!(client
                .receive_voice_screen_pcm(generation, snapshot.screen.watch_serial.unwrap())
                .is_empty());
        });
    }

    #[test]
    fn screen_pcm_submit_rejects_malformed_frames_and_inactive_calls() {
        let (client, mut commands) = super::super::tests::client_with_session();
        client.join_voice(1, 2).unwrap();
        commands.try_recv().unwrap();
        let generation = client.voice_snapshot().generation;
        assert!(matches!(
            client.submit_voice_screen_pcm(generation, 1, 1, vec![0; PCM_SAMPLES_PER_FRAME - 1]),
            Err(CoreError::InvalidState { message }) if message == "Expected 1920 interleaved PCM samples"
        ));
        assert!(matches!(
            client.submit_voice_screen_pcm(generation, 1, 1, vec![0; PCM_SAMPLES_PER_FRAME]),
            Err(CoreError::InvalidState { message }) if message == "Voice session is not ready"
        ));

        client.join_voice(0, 7).unwrap();
        assert!(matches!(
            client.submit_voice_screen_pcm(generation, 1, 1, vec![0; PCM_SAMPLES_PER_FRAME]),
            Err(CoreError::InvalidState { message }) if message == "Voice session is inactive"
        ));
    }

    #[test]
    fn pcm_collects_only_the_owner_and_leaves_later_ticks_queued() {
        let frame = |user_id, samples| ReceivedUserPcm {
            user_id,
            ssrc: user_id as u32,
            samples,
        };
        let mut ticks = [
            vec![
                frame(5, vec![7; PCM_SAMPLES_PER_FRAME]),
                frame(4, vec![1; PCM_SAMPLES_PER_FRAME]),
            ],
            vec![frame(5, vec![8; PCM_SAMPLES_PER_FRAME])],
            vec![frame(4, vec![2; 2])],
            vec![frame(4, vec![3; PCM_SAMPLES_PER_FRAME + 2])],
            vec![frame(4, vec![4; PCM_SAMPLES_PER_FRAME])],
        ]
        .into_iter();

        let samples = collect_owner_pcm(4, &mut ticks);
        let (chunks, remainder) = samples.as_chunks::<PCM_SAMPLES_PER_FRAME>();
        assert!(remainder.is_empty());
        assert_eq!(chunks.len(), 3);
        assert_eq!(chunks[0], [1; PCM_SAMPLES_PER_FRAME]);
        let padded = &chunks[1];
        assert_eq!(&padded[..2], &[2, 2]);
        assert!(padded[2..].iter().all(|sample| *sample == 0));
        assert_eq!(chunks[2], [3; PCM_SAMPLES_PER_FRAME]);
        assert_eq!(collect_owner_pcm(4, ticks), vec![4; PCM_SAMPLES_PER_FRAME]);
    }

    #[test]
    fn screen_stop_on_a_closed_queue_releases_media_and_reports_unknown_server_state() {
        for publish in [true, false] {
            let voice = coordinator(Some(1));
            let (sender, commands) = mpsc::channel(1);
            start(&voice, publish, if publish { 3 } else { 4 }, &sender).unwrap();
            drop(commands);
            voice.stop_screen_locked(&mut voice.state.lock_recover(), publish, None);
            if publish {
                assert!(voice.state.lock_recover().screen.outgoing.is_none());
            } else {
                assert!(voice.state.lock_recover().screen.viewers.is_empty());
            }
            assert_eq!(
                voice.snapshot().screen.error.as_deref(),
                Some(STOP_UNCONFIRMED)
            );
        }
    }

    #[test]
    fn stalled_screen_stop_expires_without_sending_a_late_command() {
        rt().block_on(async {
            let voice = coordinator(Some(1));
            let (sender, mut commands) = mpsc::channel(1);
            start(&voice, true, 3, &sender).unwrap();
            voice.stop_screen_locked(&mut voice.state.lock_recover(), true, None);
            tokio::time::timeout(STOP_QUEUE_TIMEOUT + Duration::from_secs(2), async {
                while voice.state.lock_recover().screen.outgoing.is_some() {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            assert_eq!(
                voice.snapshot().screen.error.as_deref(),
                Some(STOP_UNCONFIRMED)
            );
            assert!(commands.try_recv().is_ok());
            assert!(commands.try_recv().is_err());
            assert_eq!(sender.capacity(), 1);
        });
    }

    #[test]
    fn full_queue_rejects_start_and_defers_watch_stop_until_there_is_capacity() {
        rt().block_on(async {
            let voice = coordinator(Some(1));
            let (sender, mut commands) = mpsc::channel(1);
            let filler = VoiceCommand::default();
            sender.try_send(vec![filler]).unwrap();
            assert!(start(&voice, false, 4, &sender).is_err());
            assert_eq!(voice.snapshot().screen, VoiceScreenState::default());
            assert_eq!(commands.try_recv().unwrap(), vec![filler]);

            let watch = start(&voice, false, 4, &sender).unwrap();
            assert_eq!(voice.snapshot().screen.watching, Some(4));
            assert!(start(&voice, false, 5, &sender).is_err());
            voice.stop_screen_locked(&mut voice.state.lock_recover(), false, None);
            assert_eq!(voice.snapshot().screen.watching, None);
            assert_eq!(voice.snapshot().screen.watch_serial, None);
            assert!(start(&voice, false, 5, &sender).is_err());
            assert_eq!(
                commands.try_recv().unwrap()[0].stream,
                Some(StreamCommand::Watch(watch))
            );
            let stop = tokio::time::timeout(Duration::from_secs(2), commands.recv())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(stop[0].stream, Some(StreamCommand::Stop(watch)));

            let next = start(&voice, false, 5, &sender).unwrap();
            assert_eq!(
                commands.try_recv().unwrap()[0].stream,
                Some(StreamCommand::Watch(next))
            );
            voice.dispatch("STREAM_DELETE", &json!({"stream_key":watch.key()}));
            assert_eq!(voice.snapshot().screen.watching, Some(5));
        });
    }

    #[test]
    fn publisher_and_viewer_project_independently_and_close_on_scoped_events() {
        let voice = coordinator(Some(1));
        let (sender, mut commands) = mpsc::channel(4);
        let publish = start(&voice, true, 3, &sender).unwrap();
        let watch = start(&voice, false, 4, &sender).unwrap();
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Start(publish))
        );
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Watch(watch))
        );
        let snapshot = voice.snapshot();
        assert!(snapshot.screen.sharing);
        assert!(!snapshot.screen.ready);
        assert_eq!(snapshot.screen.watching, Some(4));
        let first_serial = snapshot.screen.publish_serial.unwrap();
        assert_ne!(snapshot.screen.watch_serial, Some(first_serial));
        assert_eq!(snapshot.screen.publish_audio_epoch, None);

        voice.dispatch_inner(
            "STREAM_SERVER_UPDATE",
            &json!({"stream_key":publish.key(),"endpoint":"fixture.discord.gg","token":"fixture"}),
            false,
        );
        voice.dispatch_inner(
            "STREAM_CREATE",
            &json!({"stream_key":publish.key(),"rtc_server_id":"30","rtc_channel_id":"41"}),
            false,
        );
        voice.dispatch_inner(
            "STREAM_CREATE",
            &json!({"stream_key":watch.key(),"rtc_server_id":"50"}),
            false,
        );
        let publishing_serial = {
            let state = voice.state.lock_recover();
            let outgoing = state.screen.active(true).unwrap();
            assert_eq!(outgoing.serial, first_serial);
            assert_eq!(outgoing.rtc, Some((30, 41)));
            assert!(outgoing.server.is_some());
            assert_eq!(state.screen.active(false).unwrap().rtc, Some((50, 50)));
            outgoing.serial
        };
        voice.dispatch(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"8","channel_id":"9","user_id":"4"}),
        );
        assert_eq!(voice.snapshot().screen.watching, Some(4));
        voice.dispatch(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"9","user_id":"4"}),
        );
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(watch))
        );
        assert_eq!(voice.snapshot().screen.watching, None);
        assert!(voice.snapshot().screen.sharing);

        voice.stop_screen_locked(&mut voice.state.lock_recover(), true, None);
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(publish))
        );
        voice.dispatch(
            "STREAM_SERVER_UPDATE",
            &json!({"stream_key":publish.key(),"endpoint":null}),
        );
        assert_eq!(
            voice.snapshot().screen,
            VoiceScreenState {
                publish_closing: true,
                ..VoiceScreenState::default()
            }
        );
        assert!(start(&voice, true, 3, &sender).is_err());
        voice.dispatch(
            "STREAM_DELETE",
            &json!({"stream_key":publish.key(),"reason":"user_requested"}),
        );
        start(&voice, true, 3, &sender).unwrap();
        let reopened = voice.snapshot();
        assert_eq!(reopened.generation, snapshot.generation);
        assert_ne!(reopened.screen.publish_serial.unwrap(), first_serial);
        assert_eq!(reopened.screen.publish_audio_epoch, None);
        let mut state = voice.state.lock_recover();
        assert!(
            state
                .screen
                .attempt(true, publishing_serial, Phase::Active)
                .is_none()
        );
    }

    #[test]
    fn screen_pcm_submit_is_scoped_to_the_active_publication() {
        let voice = coordinator(Some(1));
        let (sender, mut commands) = mpsc::channel(4);
        let publish = start(&voice, true, 3, &sender).unwrap();
        start(&voice, false, 4, &sender).unwrap();
        let snapshot = voice.snapshot();
        let publish_serial = snapshot.screen.publish_serial.unwrap();
        let watch_serial = snapshot.screen.watch_serial.unwrap();
        let samples = [0; PCM_SAMPLES_PER_FRAME];
        let submit = |serial| {
            voice
                .state
                .lock_recover()
                .screen
                .send_pcm(serial, 1, &samples)
        };
        assert!(matches!(
            submit(watch_serial),
            Err(CoreError::InvalidState { message }) if message == "Screen publication is inactive"
        ));
        assert!(matches!(
            submit(publish_serial),
            Err(CoreError::InvalidState { message }) if message == "Screen publication is not ready"
        ));

        // A server removal during setup retires the leg before Discord acknowledges the stop.
        voice.dispatch(
            "STREAM_SERVER_UPDATE",
            &json!({"stream_key":publish.key(),"endpoint":null}),
        );
        let failed = voice.snapshot();
        assert_eq!(failed.generation, snapshot.generation);
        assert_eq!(failed.screen.publish_serial, None);
        assert_eq!(failed.screen.publish_audio_epoch, None);
        assert_eq!(failed.screen.watch_serial, Some(watch_serial));
        assert!(matches!(
            submit(publish_serial),
            Err(CoreError::InvalidState { message }) if message == "Screen publication is inactive"
        ));
        commands.try_recv().unwrap();
        commands.try_recv().unwrap();
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(publish))
        );
    }

    #[test]
    fn watch_scope_follows_guild_voice_state_and_dm_stream_dispatches() {
        let account = pc_account::AccountState::default();
        let guild = target(Some(1), 2, 4).unwrap();
        let dm = target(None, 7, 4).unwrap();
        assert!(!can_watch(&account, guild));
        assert!(!can_watch(&account, dm));
        account
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id":"1","channel_id":"2","user_id":"4","self_stream":true}),
            )
            .unwrap();
        assert!(can_watch(&account, guild));
        assert!(!can_watch(&account, target(Some(9), 2, 4).unwrap()));
        assert!(!can_watch(&account, target(Some(1), 6, 4).unwrap()));

        account
            .apply_dispatch("STREAM_CREATE", json!({"stream_key":"call:7:4"}))
            .unwrap();
        assert!(can_watch(&account, dm));
        account
            .apply_dispatch("STREAM_DELETE", json!({"stream_key":"call:7:4"}))
            .unwrap();
        assert!(!can_watch(&account, dm));

        // Began while both were in the call: only the voice state names it before the request.
        for sharing in [true, false] {
            account
                .apply_dispatch(
                    "VOICE_STATE_UPDATE",
                    json!({"guild_id":null,"channel_id":"7","user_id":"4","self_stream":sharing}),
                )
                .unwrap();
            assert_eq!(can_watch(&account, dm), sharing);
        }

        // Began before this client joined: the call names it.
        let call = |sharing: bool| {
            json!({"channel_id":"7","ringing":[],"voice_states":[
                {"user_id":"4","channel_id":"7","self_stream":sharing}
            ]})
        };
        account.apply_dispatch("CALL_CREATE", call(true)).unwrap();
        assert!(can_watch(&account, dm));
        assert!(!can_watch(&account, target(None, 7, 5).unwrap()));
        assert!(!can_watch(&account, target(None, 8, 4).unwrap()));
        account.apply_dispatch("CALL_CREATE", call(false)).unwrap();
        assert!(!can_watch(&account, dm));
    }

    #[test]
    fn server_removal_retires_watch_and_reset_cancels_pending_cleanup() {
        let voice = coordinator(None);
        let (sender, mut commands) = mpsc::channel(1);
        let watch = start(&voice, false, 4, &sender).unwrap();
        voice.dispatch(
            "STREAM_SERVER_UPDATE",
            &json!({"stream_key":watch.key(),"endpoint":null}),
        );
        let snapshot = voice.snapshot();
        assert_eq!(snapshot.screen.watching, None);
        assert_eq!(
            snapshot.screen.error.as_deref(),
            Some("Discord removed the screen share server")
        );
        assert_eq!(
            voice
                .state
                .lock_recover()
                .screen
                .stops()
                .collect::<Vec<_>>(),
            vec![StreamCommand::Stop(watch).into()]
        );

        voice.dispatch("CALL_DELETE", &json!({"channel_id":"2"}));
        assert_ne!(voice.snapshot().generation, snapshot.generation);
        assert_eq!(voice.snapshot().screen, VoiceScreenState::default());
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Watch(watch))
        );
        drop(sender);
        assert!(rt().block_on(async {
            tokio::time::timeout(Duration::from_secs(2), commands.recv())
                .await
                .unwrap()
                .is_none()
        }));
    }

    #[test]
    fn joining_a_new_call_batches_screen_teardown_before_the_voice_commands() {
        let (client, mut commands) = super::super::tests::client_with_session();
        client.join_voice(1, 2).unwrap();
        commands.try_recv().unwrap();
        let generation = client.voice_snapshot().generation;
        let sender = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        let publish = start(&client.voice, true, 3, &sender).unwrap();
        let watch = start(&client.voice, false, 4, &sender).unwrap();
        commands.try_recv().unwrap();
        commands.try_recv().unwrap();

        client.join_voice(0, 7).unwrap();
        let batch = commands.try_recv().unwrap();
        assert_eq!(batch.len(), 4);
        assert_eq!(batch[0].stream, Some(StreamCommand::Stop(publish)));
        assert_eq!(batch[1].stream, Some(StreamCommand::Stop(watch)));
        assert_eq!(batch[2].guild_id, NonZeroU64::new(1));
        assert_eq!(batch[2].channel_id, None);
        assert_eq!(batch[3].guild_id, None);
        assert_eq!(batch[3].channel_id, NonZeroU64::new(7));

        let new_watch = start(&client.voice, false, 4, &sender).unwrap();
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Watch(new_watch))
        );
        client.stop_voice_screen(generation, true).unwrap();
        client
            .voice
            .dispatch("STREAM_DELETE", &json!({"stream_key":watch.key()}));
        let snapshot = client.voice_snapshot();
        assert_ne!(snapshot.generation, generation);
        assert_eq!(snapshot.screen.watching, Some(4));
        assert!(!snapshot.screen.sharing);
        assert!(commands.try_recv().is_err());
    }

    #[test]
    fn watches_multiple_streams_concurrently_up_to_limit_and_closes_independently() {
        let voice = coordinator(Some(1));
        let (sender, mut commands) = mpsc::channel(8);
        let first = start(&voice, false, 4, &sender).unwrap();
        let second = start(&voice, false, 5, &sender).unwrap();
        let third = start(&voice, false, 6, &sender).unwrap();
        let fourth = start(&voice, false, 7, &sender).unwrap();
        assert!(matches!(
            start(&voice, false, 8, &sender),
            Err(CoreError::InvalidState { message }) if message == "Maximum number of watched screen shares reached"
        ));
        // Reopening an already-watched owner is idempotent even at the cap.
        assert!(start(&voice, false, 5, &sender).is_ok());

        for target in [first, second, third, fourth] {
            assert_eq!(
                commands.try_recv().unwrap()[0].stream,
                Some(StreamCommand::Watch(target))
            );
        }
        assert!(commands.try_recv().is_err());

        let snapshot = voice.snapshot();
        let watcher_ids: Vec<u64> = snapshot.screen.watchers.iter().map(|w| w.user_id).collect();
        assert_eq!(watcher_ids, vec![4, 5, 6, 7]);
        assert_eq!(snapshot.screen.watching, Some(4));
        let second_serial = snapshot.screen.watchers[1].watch_serial;
        let first_serial = snapshot.screen.watchers[0].watch_serial;
        assert_ne!(first_serial, second_serial);

        // Setup events stay isolated per stream key.
        voice.dispatch_inner(
            "STREAM_CREATE",
            &json!({"stream_key":first.key(),"rtc_server_id":"50"}),
            false,
        );
        voice.dispatch_inner(
            "STREAM_CREATE",
            &json!({"stream_key":second.key(),"rtc_server_id":"60"}),
            false,
        );
        {
            let state = voice.state.lock_recover();
            assert_eq!(state.screen.viewers[0].rtc, Some((50, 50)));
            assert_eq!(state.screen.viewers[1].rtc, Some((60, 60)));
        }

        // Stopping one viewer leaves the other three untouched.
        voice.stop_screen_viewer_locked(&mut voice.state.lock_recover(), 4, None);
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(first))
        );
        let after_stop = voice.snapshot();
        let remaining_ids: Vec<u64> = after_stop
            .screen
            .watchers
            .iter()
            .map(|w| w.user_id)
            .collect();
        assert_eq!(remaining_ids, vec![5, 6, 7]);
        assert_eq!(after_stop.screen.watching, Some(5));
        assert_eq!(after_stop.screen.watch_serial, Some(second_serial));

        // When one streamer leaves the voice channel, only their viewer closes.
        voice.dispatch(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"99","user_id":"6"}),
        );
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(third))
        );
        let after_leave: Vec<u64> = voice
            .snapshot()
            .screen
            .watchers
            .iter()
            .map(|w| w.user_id)
            .collect();
        assert_eq!(after_leave, vec![5, 7]);

        // Server removal for one stream only retires that stream.
        voice.dispatch(
            "STREAM_SERVER_UPDATE",
            &json!({"stream_key":second.key(),"endpoint":null}),
        );
        assert_eq!(
            commands.try_recv().unwrap()[0].stream,
            Some(StreamCommand::Stop(second))
        );
        let after_error: Vec<u64> = voice
            .snapshot()
            .screen
            .watchers
            .iter()
            .map(|w| w.user_id)
            .collect();
        assert_eq!(after_error, vec![7]);
    }
}

#[cfg(test)]
mod quality_tests {
    use super::VoiceScreenQuality;

    #[test]
    fn screen_quality_accepts_presets_and_rejects_unusable_bounds() {
        let preset = VoiceScreenQuality {
            width: 3840,
            height: 2160,
            framerate: 60,
            bitrate: 16_000_000,
        };
        let validated = preset.validated().expect("4K60 is a valid preset");
        assert_eq!((validated.width, validated.framerate), (3840, 60));
        for bad in [
            VoiceScreenQuality {
                width: 7680,
                ..preset
            },
            VoiceScreenQuality {
                height: 0,
                ..preset
            },
            VoiceScreenQuality {
                framerate: 120,
                ..preset
            },
            VoiceScreenQuality {
                bitrate: 50_000_000,
                ..preset
            },
        ] {
            assert!(bad.validated().is_none());
        }
    }
}
