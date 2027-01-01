//! Live Songbird voice session. PCM is interleaved stereo at 48 kHz.
pub use crate::camera::{ReceivedCameraFrame, VideoControl};
use crate::{
    Secret,
    camera::CallCamera,
    driver::{voice_url, voice_url_rejection},
};
use pc_model::locks::LockRecover;
use songbird::{
    Config, ConnectionInfo as SongbirdInfo,
    driver::{Channels, DecodeConfig, DecodeMode, Driver, MixMode, SampleRate},
    error::ConnectionError,
    events::{CoreEvent, Event, EventContext, EventHandler, context_data::DisconnectReason},
    id::{ChannelId, GuildId, UserId},
    input::{Input, RawAdapter},
};
use std::{
    collections::HashMap,
    io::{self, Read, Seek, SeekFrom},
    num::NonZeroU64,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender, TrySendError},
    },
    time::Duration,
};
use symphonia::core::io::MediaSource;
use tokio::sync::{Notify, mpsc as async_mpsc, watch};

pub const PCM_SAMPLES_PER_FRAME: usize = 1920;
const QUEUE_FRAMES: usize = 12;
#[derive(Clone, Debug)]
pub struct ConnectionInfo {
    pub guild: u64,
    pub channel: u64,
    pub user: u64,
    pub session: Secret,
    pub endpoint: String,
    pub token: Secret,
    /// Offer receive-only H.265 in SelectProtocol. Only set when the app can
    /// hardware-decode HEVC; sending stays H.264.
    pub hevc_receive: bool,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Connecting,
    Connected,
    Disconnected,
    Failed,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReceivedPcm {
    pub ssrc: u32,
    pub samples: Vec<i16>,
}
/// One speaker's audio for a single playout tick, before any mixing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReceivedUserPcm {
    pub user_id: u64,
    pub ssrc: u32,
    pub samples: Vec<i16>,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    InvalidConnection,
    ConnectionFailed,
    QueueFull,
    Closed,
    InvalidFrame,
}

/// How many 20 ms ticks a phrase is held back before it plays. Capture arrives in bursts
/// (AVAudioEngine fills an input tap every 100 ms), so a burst may be this late without a gap.
const MICROPHONE_LEAD_TICKS: usize = 2;
const PCM_BYTES_PER_FRAME: usize = PCM_SAMPLES_PER_FRAME * size_of::<f32>();

/// Turns bursty capture into one frame per mixer tick, with silence between phrases.
struct PcmReader {
    rx: Arc<Mutex<Receiver<Vec<u8>>>>,
    pending: Vec<u8>,
    offset: usize,
    /// The first frame of a phrase, held until its lead has passed.
    held: Option<Vec<u8>>,
    waited: usize,
    playing: bool,
}
impl PcmReader {
    fn new(rx: Arc<Mutex<Receiver<Vec<u8>>>>) -> Self {
        Self {
            rx,
            pending: Vec::new(),
            offset: 0,
            held: None,
            waited: 0,
            playing: false,
        }
    }

    /// The frame for this tick, or `None` for silence.
    fn next_frame(&mut self) -> Option<Vec<u8>> {
        if !self.playing {
            if self.held.is_none() {
                self.held = self.rx.lock_recover().try_recv().ok();
                self.waited = 0;
            }
            self.held.as_ref()?;
            if self.waited < MICROPHONE_LEAD_TICKS {
                self.waited += 1;
                return None;
            }
            self.playing = true;
            return self.held.take();
        }
        let frame = self.rx.lock_recover().try_recv().ok();
        self.playing = frame.is_some();
        frame
    }
}
impl Read for PcmReader {
    /// Returns at most the rest of one frame. Symphonia reads ahead in blocks of up to 32 KiB,
    /// four frames; filling those from a live queue would splice silence into speech.
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        if out.is_empty() {
            return Ok(0);
        }
        if self.offset == self.pending.len() {
            self.offset = 0;
            match self.next_frame() {
                Some(frame) => self.pending = frame,
                None => {
                    self.pending.clear();
                    self.pending.resize(PCM_BYTES_PER_FRAME, 0);
                }
            }
        }
        let n = out.len().min(self.pending.len() - self.offset);
        out[..n].copy_from_slice(&self.pending[self.offset..self.offset + n]);
        self.offset += n;
        Ok(n)
    }
}
impl Seek for PcmReader {
    fn seek(&mut self, _: SeekFrom) -> io::Result<u64> {
        Err(io::ErrorKind::Unsupported.into())
    }
}
impl MediaSource for PcmReader {
    fn is_seekable(&self) -> bool {
        false
    }
    fn byte_len(&self) -> Option<u64> {
        None
    }
}
#[derive(Clone, Copy)]
struct Speaker {
    user_id: u64,
    microphone: bool,
}

struct Events {
    speakers: Arc<Mutex<HashMap<u32, Speaker>>>,
    output: async_mpsc::Sender<ReceivedPcm>,
    users: async_mpsc::Sender<Vec<ReceivedUserPcm>>,
    /// Woken whenever a playout tick queues PCM, so a waiter can block on the
    /// next tick instead of polling `try_receive_*`.
    activity: Arc<Notify>,
    users_wanted: Arc<AtomicBool>,
    screen_pcm_enabled: Option<Arc<Mutex<bool>>>,
    status: watch::Sender<Status>,
}

impl Events {
    fn queue_pcm<'a>(&self, voices: impl Iterator<Item = (u32, Option<u64>, &'a [i16])> + Clone) {
        // Hold the viewer gate until both queues have been updated so a deafen
        // transition can discard everything queued before it returns.
        let screen_pcm = self
            .screen_pcm_enabled
            .as_ref()
            .map(|gate| gate.lock_recover());
        if screen_pcm.as_deref() == Some(&false) {
            return;
        }
        let mut queued = false;
        if let Some(samples) = mix_tick(voices.clone().map(|(_, _, samples)| samples)) {
            queued |= self
                .output
                .try_send(ReceivedPcm { ssrc: 0, samples })
                .is_ok();
        }
        if self.users_wanted.load(Ordering::Relaxed) {
            let frames = split_tick(voices);
            if !frames.is_empty() {
                queued |= self.users.try_send(frames).is_ok();
            }
        }
        if queued {
            self.activity.notify_waiters();
        }
    }
}

#[async_trait::async_trait]
impl EventHandler for Events {
    async fn act(&self, context: &EventContext<'_>) -> Option<Event> {
        match context {
            EventContext::SpeakingStateUpdate(event) => {
                if let Some(user) = event.user_id.filter(|id| id.0 != 0)
                    && event.ssrc != 0
                {
                    let mut speakers = self.speakers.lock_recover();
                    speakers.retain(|_, previous| previous.user_id != user.0);
                    speakers.insert(
                        event.ssrc,
                        Speaker {
                            user_id: user.0,
                            microphone: event.speaking.microphone(),
                        },
                    );
                }
            }
            EventContext::ClientDisconnect(event) => {
                self.speakers
                    .lock_recover()
                    .retain(|_, speaker| speaker.user_id != event.user_id.0);
            }
            EventContext::VoiceTick(tick) => {
                self.queue_pcm(tick.speaking.iter().filter_map(|(&ssrc, data)| {
                    let samples = data.decoded_voice.as_deref()?;
                    Some((ssrc, data.user_id.map(|user| user.0), samples))
                }));
            }
            EventContext::DriverConnect(_) | EventContext::DriverReconnect(_) => {
                self.status.send_replace(Status::Connected);
            }
            EventContext::DriverDisconnect(_) => {
                self.speakers.lock_recover().clear();
                self.status.send_replace(Status::Disconnected);
            }
            _ => {}
        }
        None
    }
}
/// Privacy-safe label for a Songbird connection failure (never includes URLs, tokens or payloads).
fn describe_connection_error(why: &ConnectionError) -> String {
    match why {
        ConnectionError::AttemptDiscarded => "driver: attempt-discarded".into(),
        ConnectionError::Crypto(_) => "driver: crypto".into(),
        ConnectionError::CryptoInvalidLength => "driver: crypto-key-length".into(),
        ConnectionError::CryptoModeInvalid => "driver: crypto-mode-or-dave-invalid".into(),
        ConnectionError::CryptoModeUnavailable => "driver: crypto-mode-unavailable".into(),
        ConnectionError::DaveCreateKeyPackageError(_) => "driver: dave-key-package".into(),
        ConnectionError::DaveInitializationError(_) => "driver: dave-init".into(),
        ConnectionError::EndpointUrl => "driver: endpoint-url".into(),
        ConnectionError::IllegalDiscoveryResponse => "driver: illegal-discovery".into(),
        ConnectionError::IllegalIp => "driver: illegal-ip".into(),
        ConnectionError::IllegalVideoNegotiation => "driver: illegal-video".into(),
        ConnectionError::Io(err) => format!("driver: io({:?})", err.kind()),
        ConnectionError::Json(_) => "driver: json".into(),
        ConnectionError::InterconnectFailure(_) => "driver: interconnect".into(),
        ConnectionError::TimedOut => "driver: timed-out".into(),
        ConnectionError::Ws(_) => format!("driver: ws({:?})", DisconnectReason::from(why)),
        _ => format!("driver: {:?}", DisconnectReason::from(why)),
    }
}

/// Owns one connection. No audio devices are opened.
pub struct VoiceRuntime {
    camera: CallCamera,
    speakers: Arc<Mutex<HashMap<u32, Speaker>>>,
    driver: Driver,
    input: SyncSender<Vec<u8>>,
    input_rx: Arc<Mutex<Receiver<Vec<u8>>>>,
    output: async_mpsc::Receiver<ReceivedPcm>,
    users: async_mpsc::Receiver<Vec<ReceivedUserPcm>>,
    activity: Arc<Notify>,
    users_wanted: Arc<AtomicBool>,
    screen_pcm_enabled: Option<Arc<Mutex<bool>>>,
    status: watch::Sender<Status>,
    muted: bool,
    screen: Option<bool>,
}
impl VoiceRuntime {
    pub async fn connect(info: ConnectionInfo) -> Result<Self, Error> {
        Self::connect_media(info, None, None)
            .await
            .map_err(|(err, _)| err)
    }

    /// Connects a voice leg and returns a privacy-safe failure reason when it fails.
    pub async fn connect_diagnosed(info: ConnectionInfo) -> Result<Self, (Error, String)> {
        Self::connect_media(info, None, None).await
    }

    /// The screen transport has its own voice socket and DAVE group.
    /// A publisher announces `quality`, or the default screen profile when it is `None`.
    pub async fn connect_screen(
        info: ConnectionInfo,
        publish: bool,
        quality: Option<crate::camera::VideoQuality>,
    ) -> Result<Self, Error> {
        Self::connect_media(info, Some(publish), quality)
            .await
            .map_err(|(err, _)| err)
    }

    async fn connect_media(
        info: ConnectionInfo,
        screen: Option<bool>,
        quality: Option<crate::camera::VideoQuality>,
    ) -> Result<Self, (Error, String)> {
        if voice_url(&info.endpoint).is_err() {
            return Err((
                Error::InvalidConnection,
                format!("invalid endpoint: {}", voice_url_rejection(&info.endpoint)),
            ));
        }
        let nz = |value, field: &str| {
            NonZeroU64::new(value)
                .ok_or_else(|| (Error::InvalidConnection, format!("zero {field}")))
        };
        if info.session.expose().is_empty() || info.token.expose().is_empty() {
            return Err((Error::InvalidConnection, "empty session or token".into()));
        }
        let guild = nz(info.guild, "guild")?;
        // Go Live uses its RTC server ID for Identify and RTC server ID minus one for MLS.
        let group = if screen.is_some() {
            nz(info.guild - 1, "screen-group")?
        } else {
            nz(info.channel, "channel")?
        };
        // The patched dependency enforces nonzero supported DAVE negotiation and
        // gates both media paths until a real MLS session is ready.
        let connection = SongbirdInfo {
            guild_id: GuildId(guild),
            channel_id: ChannelId(group),
            user_id: UserId(nz(info.user, "user")?),
            endpoint: info.endpoint,
            session_id: info.session.expose().to_owned(),
            token: info.token.expose().to_owned(),
        };
        let (input, rx) = mpsc::sync_channel(QUEUE_FRAMES);
        let input_rx = Arc::new(Mutex::new(rx));
        let (output_tx, output) = async_mpsc::channel(QUEUE_FRAMES);
        let (users_tx, users) = async_mpsc::channel(QUEUE_FRAMES);
        let viewer = screen == Some(false);
        let users_wanted = Arc::new(AtomicBool::new(viewer));
        let screen_pcm_enabled = viewer.then(|| Arc::new(Mutex::new(false)));
        let activity = Arc::new(Notify::new());
        let (status, _) = watch::channel(Status::Connecting);
        let camera = screen.map_or_else(
            || CallCamera::voice(info.hevc_receive),
            |publish| CallCamera::screen(publish, quality, info.hevc_receive),
        );
        let mut config = Config::default().decode_mode(DecodeMode::Decode(DecodeConfig::new(
            Channels::Stereo,
            SampleRate::Hz48000,
        )));
        config.camera = Some(camera.handle.clone());
        if screen == Some(true) {
            config = config.mix_mode(MixMode::Stereo);
        }
        let mut driver = Driver::new(config);
        let speakers = Arc::new(Mutex::new(HashMap::new()));
        for event in [
            CoreEvent::SpeakingStateUpdate,
            CoreEvent::ClientDisconnect,
            CoreEvent::VoiceTick,
            CoreEvent::DriverConnect,
            CoreEvent::DriverReconnect,
            CoreEvent::DriverDisconnect,
        ] {
            driver.add_global_event(
                event.into(),
                Events {
                    speakers: speakers.clone(),
                    output: output_tx.clone(),
                    users: users_tx.clone(),
                    activity: activity.clone(),
                    users_wanted: users_wanted.clone(),
                    screen_pcm_enabled: screen_pcm_enabled.clone(),
                    status: status.clone(),
                },
            );
        }
        if screen.is_none() {
            driver.play_only_input(microphone_input(input_rx.clone()));
        }
        match tokio::time::timeout(Duration::from_secs(20), driver.connect(connection)).await {
            Ok(Ok(())) => {}
            Ok(Err(why)) => {
                driver.leave();
                status.send_replace(Status::Failed);
                return Err((Error::ConnectionFailed, describe_connection_error(&why)));
            }
            Err(_) => {
                driver.leave();
                status.send_replace(Status::Failed);
                return Err((Error::ConnectionFailed, "driver connect timed out".into()));
            }
        }
        Ok(Self {
            camera,
            speakers,
            driver,
            input,
            input_rx,
            output,
            users,
            activity,
            users_wanted,
            screen_pcm_enabled,
            status,
            muted: false,
            screen,
        })
    }
    /// Voice WebSocket microphone flags keyed by Discord user, including explicit silence.
    pub fn microphone_states(&self) -> HashMap<u64, bool> {
        self.speakers
            .lock_recover()
            .values()
            .map(|speaker| (speaker.user_id, speaker.microphone))
            .collect()
    }
    pub fn status(&self) -> Status {
        *self.status.borrow()
    }
    /// Heartbeat round trip, encryption mode and DAVE state of the current voice connection.
    /// `None` before the voice WebSocket has been opened.
    pub fn connection_stats(&self) -> Option<crate::camera::ConnectionStats> {
        self.camera.handle.connection().map(|media| media.stats())
    }
    pub fn subscribe_status(&self) -> watch::Receiver<Status> {
        self.status.subscribe()
    }
    /// Submit one 20ms frame without blocking the audio callback.
    pub fn send_pcm(&self, samples: &[i16]) -> Result<(), Error> {
        if samples.len() != PCM_SAMPLES_PER_FRAME {
            return Err(Error::InvalidFrame);
        }
        if self.screen.is_some() || self.status() != Status::Connected {
            return Err(Error::Closed);
        }
        if self.muted {
            return Ok(());
        }
        let bytes = samples
            .iter()
            .flat_map(|&v| (v as f32 / 32768.0).to_le_bytes())
            .collect();
        self.input.try_send(bytes).map_err(|e| match e {
            TrySendError::Full(_) => Error::QueueFull,
            TrySendError::Disconnected(_) => Error::Closed,
        })
    }

    /// The current publisher's usable audio transport epoch, after speaking and
    /// Go Live announcements have reached the voice WebSocket.
    pub fn screen_audio_epoch(&self) -> Option<u64> {
        if self.screen != Some(true) || self.status() != Status::Connected {
            return None;
        }
        self.camera.handle.screen_audio_epoch()
    }

    /// Submit selected-source PCM directly to the publisher's bounded mixer queue.
    pub fn send_screen_pcm(&self, epoch: u64, samples: &[i16]) -> Result<(), Error> {
        if samples.len() != PCM_SAMPLES_PER_FRAME {
            return Err(Error::InvalidFrame);
        }
        if self.screen != Some(true) || self.status() != Status::Connected {
            return Err(Error::Closed);
        }
        if self.camera.handle.enqueue_screen_audio(epoch, samples) {
            Ok(())
        } else {
            Err(Error::Closed)
        }
    }
    pub async fn receive_pcm(&mut self) -> Option<ReceivedPcm> {
        self.output.recv().await
    }
    pub fn try_receive_pcm(&mut self) -> Option<ReceivedPcm> {
        self.output.try_recv().ok()
    }
    pub fn try_receive_pcm_per_user(&mut self) -> Option<Vec<ReceivedUserPcm>> {
        self.users_wanted.store(true, Ordering::Relaxed);
        self.users.try_recv().ok()
    }
    /// Woken on every playout tick that queues PCM. Clone it, register a
    /// `notified()` future on it, then drain: a tick queued after registration
    /// wakes the waiter even if the drain found nothing.
    pub fn pcm_activity(&self) -> Arc<Notify> {
        self.activity.clone()
    }
    /// Enable PCM delivery for a Go Live viewer and discard both queues on a change.
    pub fn set_screen_pcm_enabled(&mut self, enabled: bool) {
        let Some(gate) = &self.screen_pcm_enabled else {
            return;
        };
        let mut current = gate.lock_recover();
        if *current == enabled {
            return;
        }
        *current = enabled;
        while self.output.try_recv().is_ok() {}
        while self.users.try_recv().is_ok() {}
    }
    pub fn mute(&mut self, muted: bool) {
        if self.screen.is_some() || self.muted == muted {
            return;
        }
        self.muted = muted;
        self.driver.mute(muted);
        if muted {
            self.driver.stop();
            while self.input_rx.lock_recover().try_recv().is_ok() {}
        } else {
            self.driver
                .play_only_input(microphone_input(self.input_rx.clone()));
        }
    }
    pub fn camera_status(&self) -> (Option<u32>, bool) {
        if self.status() == Status::Connected {
            self.camera.status()
        } else {
            (None, false)
        }
    }
    pub fn set_camera(&self, enabled: bool) -> bool {
        self.camera.announce(enabled)
    }
    pub fn send_camera(&mut self, frame: &[u8]) -> std::io::Result<u32> {
        if self.status() == Status::Connected {
            self.camera.send(frame)
        } else {
            Ok(0)
        }
    }
    /// What the encoder feeding `send_camera` should do, from the server's feedback.
    pub fn video_control(&mut self) -> Option<VideoControl> {
        (self.status() == Status::Connected)
            .then(|| self.camera.video_control())
            .flatten()
    }
    /// Ask `user`'s sender for a keyframe.
    pub fn request_keyframe(&mut self, user: u64) {
        if self.status() == Status::Connected {
            self.camera.request_keyframe(user);
        }
    }
    pub fn drain_camera(&mut self) -> Vec<ReceivedCameraFrame> {
        if self.status() == Status::Connected {
            self.camera.drain()
        } else {
            Vec::new()
        }
    }
    pub fn shutdown(&mut self) {
        self.set_screen_pcm_enabled(false);
        self.camera.handle.close();
        self.driver.leave();
        self.status.send_replace(Status::Disconnected);
    }
}
impl Drop for VoiceRuntime {
    fn drop(&mut self) {
        self.shutdown();
    }
}

// Each VoiceTick is one 20 ms playout instant, shared by all SSRCs.
fn mix_tick<'a>(voices: impl Iterator<Item = &'a [i16]>) -> Option<Vec<i16>> {
    let mut voices = voices.filter(|voice| !voice.is_empty());
    let first = voices.next()?;
    // Most voice ticks contain silence or a single speaker. Only simultaneous
    // speakers need the wider accumulator before clipping.
    let Some(second) = voices.next() else {
        let mut frame = first[..first.len().min(PCM_SAMPLES_PER_FRAME)].to_vec();
        frame.resize(PCM_SAMPLES_PER_FRAME, 0);
        return Some(frame);
    };
    let mut mixed = vec![0_i64; PCM_SAMPLES_PER_FRAME];
    for voice in [first, second].into_iter().chain(voices) {
        for (sum, sample) in mixed.iter_mut().zip(voice) {
            *sum += i64::from(*sample);
        }
    }
    Some(
        mixed
            .into_iter()
            .map(|s| s.clamp(i16::MIN as i64, i16::MAX as i64) as i16)
            .collect(),
    )
}

// Per-speaker view of the same tick. SSRCs without audio are omitted.
fn split_tick<'a>(
    voices: impl Iterator<Item = (u32, Option<u64>, &'a [i16])>,
) -> Vec<ReceivedUserPcm> {
    voices
        .filter(|(_, _, samples)| !samples.is_empty())
        .filter_map(|(ssrc, user, samples)| {
            Some(ReceivedUserPcm {
                user_id: user?,
                ssrc,
                samples: samples.to_vec(),
            })
        })
        .collect()
}

fn microphone_input(rx: Arc<Mutex<Receiver<Vec<u8>>>>) -> Input {
    RawAdapter::new(PcmReader::new(rx), 48_000, 2).into()
}
#[cfg(test)]
mod runtime_tests {
    use super::*;
    #[test]
    fn mixes_speakers_in_one_tick_and_clips() {
        let a = [20_000, -20_000, 10];
        let b = [20_000, -20_000, 20];
        let mixed = mix_tick([a.as_slice(), b.as_slice()].into_iter()).unwrap();
        assert_eq!(&mixed[..4], &[i16::MAX, i16::MIN, 30, 0]);
        assert_eq!(mixed.len(), PCM_SAMPLES_PER_FRAME);
        assert!(mix_tick(std::iter::empty()).is_none());
        let single = mix_tick([&[][..], a.as_slice()].into_iter()).unwrap();
        assert_eq!(single.len(), PCM_SAMPLES_PER_FRAME);
        assert_eq!(&single[..4], &[20_000, -20_000, 10, 0]);
    }
    #[test]
    fn splits_one_tick_into_per_user_frames_that_sum_to_the_mix() {
        let a = [1_000, -2_000, 30];
        let b = [500, 2_000, -10];
        let mixed = mix_tick([a.as_slice(), b.as_slice()].into_iter()).unwrap();
        let frames =
            split_tick([(7, Some(42), a.as_slice()), (9, Some(43), b.as_slice())].into_iter());
        assert_eq!(frames.len(), 2);
        assert_eq!(frames[0].ssrc, 7);
        assert_eq!(frames[1].ssrc, 9);
        let mut sum = vec![0_i32; PCM_SAMPLES_PER_FRAME];
        for frame in &frames {
            for (total, sample) in sum.iter_mut().zip(&frame.samples) {
                *total += i32::from(*sample);
            }
        }
        let summed: Vec<i16> = sum.into_iter().map(|s| s as i16).collect();
        assert_eq!(summed, mixed);
    }
    #[test]
    fn omits_ssrcs_without_audio_in_a_tick() {
        let a = [10, 20];
        let frames = split_tick(
            [
                (7, Some(42), a.as_slice()),
                (8, None, a.as_slice()),
                (9, Some(43), &[][..]),
            ]
            .into_iter(),
        );
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].ssrc, 7);
        assert_eq!(frames[0].samples, vec![10, 20]);
        assert!(split_tick(std::iter::empty()).is_empty());
    }
    #[tokio::test]
    async fn queued_pcm_wakes_activity_waiters() {
        let activity = Arc::new(Notify::new());
        let (output_tx, _output) = async_mpsc::channel(1);
        let (users_tx, mut users) = async_mpsc::channel(1);
        let events = Events {
            speakers: Default::default(),
            output: output_tx,
            users: users_tx,
            activity: activity.clone(),
            users_wanted: Arc::new(AtomicBool::new(true)),
            screen_pcm_enabled: None,
            status: watch::channel(Status::Connected).0,
        };
        let notified = activity.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        let samples = [1_i16, 2];
        events.queue_pcm([(71, Some(42), samples.as_slice())].into_iter());
        tokio::time::timeout(Duration::from_secs(1), notified)
            .await
            .expect("a queued tick should wake the waiter");
        assert_eq!(users.try_recv().unwrap()[0].samples, vec![1, 2]);
    }
    #[tokio::test]
    async fn voice_socket_reassigns_and_releases_speakers() {
        let events = Events {
            speakers: Default::default(),
            output: async_mpsc::channel(1).0,
            users: async_mpsc::channel(1).0,
            activity: Arc::new(Notify::new()),
            users_wanted: Arc::new(AtomicBool::new(true)),
            screen_pcm_enabled: None,
            status: watch::channel(Status::Connected).0,
        };
        for (ssrc, user, flags) in [(7, "41", 1), (7, "42", 1), (9, "42", 0)] {
            let speaking = serde_json::from_value(serde_json::json!({
                "ssrc": ssrc, "user_id": user, "speaking": flags, "delay": 0
            }))
            .unwrap();
            events
                .act(&EventContext::SpeakingStateUpdate(speaking))
                .await;
            assert_eq!(events.speakers.lock_recover()[&ssrc].microphone, flags == 1);
        }
        {
            let speakers = events.speakers.lock_recover();
            assert_eq!(speakers.len(), 1);
            assert_eq!(speakers[&9].user_id, 42);
        }
        let disconnect = serde_json::from_value(serde_json::json!({"user_id": "42"})).unwrap();
        events
            .act(&EventContext::ClientDisconnect(disconnect))
            .await;
        assert!(events.speakers.lock_recover().is_empty());
    }

    #[tokio::test]
    async fn screen_viewer_discards_queued_pcm_and_suppresses_audio_until_enabled() {
        let (input, rx) = mpsc::sync_channel(QUEUE_FRAMES);
        let (output_tx, output) = async_mpsc::channel(QUEUE_FRAMES);
        let (users_tx, users) = async_mpsc::channel(QUEUE_FRAMES);
        let (status, _) = watch::channel(Status::Connected);
        let mut runtime = VoiceRuntime {
            camera: CallCamera::screen(false, None, false),
            speakers: Default::default(),
            driver: Driver::new(Config::default()),
            input,
            input_rx: Arc::new(Mutex::new(rx)),
            output,
            users,
            activity: Arc::new(Notify::new()),
            users_wanted: Arc::new(AtomicBool::new(true)),
            screen_pcm_enabled: Some(Arc::new(Mutex::new(false))),
            status,
            muted: false,
            screen: Some(false),
        };
        assert!(runtime.screen_audio_epoch().is_none());
        assert_eq!(
            runtime.send_pcm(&[1; PCM_SAMPLES_PER_FRAME]),
            Err(Error::Closed)
        );
        assert_eq!(
            runtime.send_screen_pcm(1, &[1; PCM_SAMPLES_PER_FRAME]),
            Err(Error::Closed)
        );
        let events = Events {
            speakers: runtime.speakers.clone(),
            output: output_tx,
            users: users_tx,
            activity: runtime.activity.clone(),
            users_wanted: runtime.users_wanted.clone(),
            screen_pcm_enabled: runtime.screen_pcm_enabled.clone(),
            status: runtime.status.clone(),
        };
        let voice = |samples: &'static [i16]| [(71, Some(42), samples)].into_iter();

        events.queue_pcm(voice(&[1]));
        assert!(runtime.try_receive_pcm().is_none());
        assert!(runtime.try_receive_pcm_per_user().is_none());
        runtime.set_screen_pcm_enabled(true);
        events.queue_pcm(voice(&[2]));
        runtime.set_screen_pcm_enabled(false);
        events.queue_pcm(voice(&[3]));
        assert!(runtime.try_receive_pcm().is_none());
        assert!(runtime.try_receive_pcm_per_user().is_none());

        runtime.set_screen_pcm_enabled(true);
        events.queue_pcm(voice(&[4]));
        assert_eq!(runtime.try_receive_pcm().unwrap().samples[0], 4);
        assert_eq!(
            runtime.try_receive_pcm_per_user().unwrap(),
            [ReceivedUserPcm {
                user_id: 42,
                ssrc: 71,
                samples: vec![4],
            }]
        );
        assert!(runtime.microphone_states().is_empty());
    }
    fn offline_microphone() -> VoiceRuntime {
        let (input, rx) = mpsc::sync_channel(QUEUE_FRAMES);
        let rx = Arc::new(Mutex::new(rx));
        let (_output_tx, output) = async_mpsc::channel(QUEUE_FRAMES);
        let (_users_tx, users) = async_mpsc::channel(QUEUE_FRAMES);
        let (status, _) = watch::channel(Status::Connected);
        VoiceRuntime {
            camera: CallCamera::screen(false, None, false),
            speakers: Default::default(),
            driver: Driver::new(Config::default()),
            input,
            input_rx: rx,
            output,
            users,
            activity: Arc::new(Notify::new()),
            users_wanted: Arc::new(AtomicBool::new(true)),
            screen_pcm_enabled: None,
            status,
            muted: false,
            screen: None,
        }
    }

    #[tokio::test]
    async fn muting_drains_queued_microphone_samples_and_drops_new_ones() {
        let mut runtime = offline_microphone();
        let rx = runtime.input_rx.clone();
        let queued = rx.lock_recover().try_recv();
        assert!(matches!(queued, Err(mpsc::TryRecvError::Empty)));
        for _ in 0..QUEUE_FRAMES {
            runtime.send_pcm(&[7; PCM_SAMPLES_PER_FRAME]).unwrap();
        }
        assert!(matches!(
            runtime.send_pcm(&[8; PCM_SAMPLES_PER_FRAME]),
            Err(Error::QueueFull)
        ));
        runtime.mute(true);
        assert!(
            matches!(rx.lock_recover().try_recv(), Err(mpsc::TryRecvError::Empty)),
            "samples queued before the mute must not be replayed after it"
        );
        for _ in 0..10 {
            runtime.send_pcm(&[9; PCM_SAMPLES_PER_FRAME]).unwrap();
        }
        assert!(
            matches!(rx.lock_recover().try_recv(), Err(mpsc::TryRecvError::Empty)),
            "a muted runtime accepts no new samples into the queue"
        );
        runtime.mute(false);
        runtime.send_pcm(&[11; PCM_SAMPLES_PER_FRAME]).unwrap();
    }
    #[test]
    fn pcm_reader_preserves_bytes_and_fills_silence() {
        let (tx, rx) = mpsc::sync_channel(1);
        tx.send((0..PCM_BYTES_PER_FRAME).map(|n| n as u8 | 1).collect())
            .unwrap();
        let mut reader = PcmReader::new(Arc::new(Mutex::new(rx)));
        let mut frame = vec![9; PCM_BYTES_PER_FRAME];
        for _ in 0..MICROPHONE_LEAD_TICKS {
            reader.read_exact(&mut frame).unwrap();
            assert!(frame.iter().all(|byte| *byte == 0));
        }
        let mut first = [0; 2];
        reader.read_exact(&mut first).unwrap();
        assert_eq!(first, [1, 1]);
        // A read never runs past the frame, however much Symphonia asks for.
        let mut rest = vec![0; 32 * 1024];
        assert_eq!(reader.read(&mut rest).unwrap(), PCM_BYTES_PER_FRAME - 2);
        assert_eq!(&rest[..2], &[3, 3]);
        reader.read_exact(&mut frame).unwrap();
        assert!(frame.iter().all(|byte| *byte == 0));
    }

    /// Drives the reader the way the mixer does, one 20 ms packet per tick, while capture
    /// delivers its frames in bursts. Returns the first sample of every packet read.
    fn play_bursts(bursts: impl Iterator<Item = usize>) -> Vec<f32> {
        use songbird::input::{LiveInput, codecs};
        use symphonia::core::audio::{AudioBufferRef, Signal};
        let (tx, rx) = mpsc::sync_channel(QUEUE_FRAMES);
        let Input::Live(input, _) = microphone_input(Arc::new(Mutex::new(rx))) else {
            panic!("expected a live PCM stream");
        };
        let LiveInput::Parsed(mut input) = input
            .promote(codecs::get_codec_registry(), codecs::get_probe())
            .unwrap()
        else {
            panic!("expected parsed PCM");
        };
        let mut next = 1.0_f32;
        let mut heard = Vec::new();
        for burst in bursts {
            for _ in 0..burst {
                let bytes = next.to_le_bytes().repeat(PCM_SAMPLES_PER_FRAME);
                tx.try_send(bytes).expect("the queue holds a normal burst");
                next += 1.0;
            }
            let packet = input.format.next_packet().unwrap();
            let AudioBufferRef::F32(decoded) = input.decoder.decode(&packet).unwrap() else {
                panic!("expected f32 PCM");
            };
            let plane = decoded.chan(0);
            assert!(
                plane.iter().all(|sample| *sample == plane[0]),
                "a packet mixes two frames or part of a gap"
            );
            heard.push(plane[0]);
        }
        heard
    }

    /// AVAudioEngine delivers its input tap every 100 ms, five frames at a time.
    #[test]
    fn capture_bursts_play_without_gaps_or_lost_frames() {
        for late in [0, 1, 2] {
            // Every third burst arrives `late` ticks behind schedule.
            let mut arrivals = vec![0; 600];
            for burst in 0..110 {
                let delay = if burst % 3 == 2 { late } else { 0 };
                arrivals[burst * 5 + delay] += 5;
            }
            let heard = play_bursts(arrivals.into_iter());
            let start = heard.iter().position(|sample| *sample != 0.0).unwrap();
            for (offset, sample) in heard[start..start + 500].iter().enumerate() {
                assert_eq!(*sample, offset as f32 + 1.0, "late {late}, tick {offset}");
            }
        }
    }

    /// The voice gate stops submitting between phrases. The last frame must still be sent,
    /// and the next phrase must not be cut up either.
    #[test]
    fn every_phrase_after_a_pause_is_continuous() {
        let mut arrivals = Vec::new();
        for _ in 0..8 {
            for _ in 0..6 {
                arrivals.extend([5, 0, 0, 0, 0]);
            }
            arrivals.extend([0; 20]);
        }
        let heard = play_bursts(arrivals.into_iter());
        let phrases: Vec<_> = heard
            .split(|sample| *sample == 0.0)
            .filter(|phrase| !phrase.is_empty())
            .map(<[f32]>::len)
            .collect();
        assert_eq!(phrases, vec![30; 8]);
    }

    #[tokio::test]
    async fn songbird_decodes_the_microphone_input() {
        let mut runtime = offline_microphone();
        let stereo = [8192, -16384].repeat(PCM_SAMPLES_PER_FRAME / 2);
        verify_microphone_packet(&runtime, &stereo);
        // ci-local supplies actual output from the Swift capture worker and
        // UniFFI contract test. Standalone cargo runs still check both channels.
        if let Some(dir) = std::env::var_os("PANECORD_TEST_PCM_DIR") {
            for rate in [44100, 48000] {
                for channels in [1, 2] {
                    let path = std::path::Path::new(&dir).join(format!("{rate}-{channels}.pcm"));
                    let bytes = std::fs::read(path).unwrap();
                    let stride = PCM_SAMPLES_PER_FRAME * 2;
                    assert_eq!(bytes.len() % stride, 0);
                    assert!((49..=50).contains(&(bytes.len() / stride)));
                    // Leave a stale frame queued across a device boundary.
                    runtime.send_pcm(&stereo).unwrap();
                    runtime.mute(true);
                    runtime.mute(false);
                    for bytes in bytes.chunks_exact(stride) {
                        let frame = bytes
                            .as_chunks::<2>()
                            .0
                            .iter()
                            .map(|pair| i16::from_le_bytes([pair[0], pair[1]]))
                            .collect::<Vec<_>>();
                        verify_microphone_packet(&runtime, &frame);
                    }
                }
            }
        }
    }

    fn verify_microphone_packet(runtime: &VoiceRuntime, samples: &[i16]) {
        use songbird::input::{LiveInput, codecs};
        use symphonia::core::audio::{AudioBufferRef, Signal};

        runtime.send_pcm(samples).unwrap();
        let Input::Live(input, _) = microphone_input(runtime.input_rx.clone()) else {
            panic!("expected a live PCM stream");
        };
        let LiveInput::Parsed(mut input) = input
            .promote(codecs::get_codec_registry(), codecs::get_probe())
            .expect("Songbird must recognize and decode the microphone format")
        else {
            panic!("expected parsed PCM");
        };
        // The lead that absorbs capture bursts is silent.
        for _ in 0..MICROPHONE_LEAD_TICKS {
            let packet = input.format.next_packet().unwrap();
            assert!(packet.buf().iter().all(|byte| *byte == 0));
        }
        let packet = input.format.next_packet().unwrap();
        let AudioBufferRef::F32(decoded) = input.decoder.decode(&packet).unwrap() else {
            panic!("expected f32 PCM");
        };
        assert_eq!(decoded.frames(), PCM_SAMPLES_PER_FRAME / 2);
        for (i, pair) in samples.as_chunks::<2>().0.iter().enumerate() {
            assert_eq!(decoded.chan(0)[i], pair[0] as f32 / 32768.0);
            assert_eq!(decoded.chan(1)[i], pair[1] as f32 / 32768.0);
        }
    }

    #[tokio::test]
    async fn rejects_invalid_credentials_before_network() {
        let info = ConnectionInfo {
            guild: 1,
            channel: 2,
            user: 3,
            session: Secret::new("session"),
            endpoint: "evil.invalid".into(),
            token: Secret::new("token"),
            hevc_receive: false,
        };
        assert!(matches!(
            VoiceRuntime::connect(info).await,
            Err(Error::InvalidConnection)
        ));
        let info = ConnectionInfo {
            guild: 0,
            channel: 2,
            user: 3,
            session: Secret::new("session"),
            endpoint: "abc.discord.media".into(),
            token: Secret::new("token"),
            hevc_receive: false,
        };
        assert!(matches!(
            VoiceRuntime::connect(info).await,
            Err(Error::InvalidConnection)
        ));
        let info = ConnectionInfo {
            guild: 1,
            channel: 2,
            user: 3,
            session: Secret::new("session"),
            endpoint: "abc.discord.media".into(),
            token: Secret::new("token"),
            hevc_receive: false,
        };
        assert!(matches!(
            VoiceRuntime::connect_screen(info, true, None).await,
            Err(Error::InvalidConnection)
        ));
    }
}
