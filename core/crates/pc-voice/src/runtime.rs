//! Live Songbird voice session. PCM is interleaved stereo at 48 kHz.
use crate::{Secret, driver::voice_url};
use songbird::{
    Config, ConnectionInfo as SongbirdInfo,
    driver::{Channels, DecodeConfig, DecodeMode, Driver, SampleRate},
    events::{CoreEvent, Event, EventContext, EventHandler},
    id::{ChannelId, GuildId, UserId},
    input::RawAdapter,
};
use std::{
    io::{self, Read, Seek, SeekFrom},
    num::NonZeroU64,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, SyncSender, TrySendError},
    },
    time::Duration,
};
use symphonia_core::io::MediaSource;
use tokio::sync::{mpsc as async_mpsc, watch};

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

struct PcmReader {
    rx: Arc<Mutex<Receiver<Vec<u8>>>>,
    pending: Vec<u8>,
    offset: usize,
}
impl Read for PcmReader {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let mut pos = 0;
        while pos < out.len() {
            if self.offset == self.pending.len() {
                self.pending = self.rx.lock().unwrap().try_recv().unwrap_or_default();
                self.offset = 0;
                if self.pending.is_empty() {
                    out[pos..].fill(0);
                    break;
                }
            }
            let n = (out.len() - pos).min(self.pending.len() - self.offset);
            out[pos..pos + n].copy_from_slice(&self.pending[self.offset..self.offset + n]);
            pos += n;
            self.offset += n;
        }
        Ok(out.len())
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
struct Events {
    output: async_mpsc::Sender<ReceivedPcm>,
    users: async_mpsc::Sender<Vec<ReceivedUserPcm>>,
    users_wanted: Arc<AtomicBool>,
    status: watch::Sender<Status>,
}
#[async_trait::async_trait]
impl EventHandler for Events {
    async fn act(&self, context: &EventContext<'_>) -> Option<Event> {
        match context {
            EventContext::VoiceTick(tick) => {
                let voices = tick
                    .speaking
                    .values()
                    .filter_map(|data| data.decoded_voice.as_deref());
                if let Some(samples) = mix_tick(voices) {
                    let _ = self.output.try_send(ReceivedPcm { ssrc: 0, samples });
                }
                // The per-speaker split is only built once a caller asks for it.
                if self.users_wanted.load(Ordering::Relaxed) {
                    let frames = split_tick(tick.speaking.iter().filter_map(|(&ssrc, data)| {
                        data.decoded_voice.as_deref().map(|samples| (ssrc, samples))
                    }));
                    if !frames.is_empty() {
                        let _ = self.users.try_send(frames);
                    }
                }
            }
            EventContext::DriverConnect(_) | EventContext::DriverReconnect(_) => {
                self.status.send_replace(Status::Connected);
            }
            EventContext::DriverDisconnect(_) => {
                self.status.send_replace(Status::Disconnected);
            }
            _ => {}
        }
        None
    }
}
/// Owns one connection. No audio devices are opened.
pub struct VoiceRuntime {
    driver: Driver,
    input: SyncSender<Vec<u8>>,
    input_rx: Arc<Mutex<Receiver<Vec<u8>>>>,
    output: async_mpsc::Receiver<ReceivedPcm>,
    users: async_mpsc::Receiver<Vec<ReceivedUserPcm>>,
    users_wanted: Arc<AtomicBool>,
    status: watch::Sender<Status>,
    muted: bool,
}
impl VoiceRuntime {
    pub async fn connect(info: ConnectionInfo) -> Result<Self, Error> {
        voice_url(&info.endpoint).map_err(|_| Error::InvalidConnection)?;
        let nz = |value| NonZeroU64::new(value).ok_or(Error::InvalidConnection);
        if info.session.expose().is_empty() || info.token.expose().is_empty() {
            return Err(Error::InvalidConnection);
        }
        nz(info.guild)?;
        nz(info.channel)?;
        nz(info.user)?;
        // The patched dependency enforces nonzero supported DAVE negotiation and
        // gates both media paths until a real MLS session is ready.
        let connection = SongbirdInfo {
            guild_id: GuildId(nz(info.guild)?),
            channel_id: ChannelId(nz(info.channel)?),
            user_id: UserId(nz(info.user)?),
            endpoint: info.endpoint,
            session_id: info.session.expose().to_owned(),
            token: info.token.expose().to_owned(),
        };
        let (input, rx) = mpsc::sync_channel(QUEUE_FRAMES);
        let input_rx = Arc::new(Mutex::new(rx));
        let (output_tx, output) = async_mpsc::channel(QUEUE_FRAMES);
        let (users_tx, users) = async_mpsc::channel(QUEUE_FRAMES);
        let users_wanted = Arc::new(AtomicBool::new(false));
        let (status, _) = watch::channel(Status::Connecting);
        let mut driver = Driver::new(Config::default().decode_mode(DecodeMode::Decode(
            DecodeConfig::new(Channels::Stereo, SampleRate::Hz48000),
        )));
        for event in [
            CoreEvent::VoiceTick,
            CoreEvent::DriverConnect,
            CoreEvent::DriverReconnect,
            CoreEvent::DriverDisconnect,
        ] {
            driver.add_global_event(
                event.into(),
                Events {
                    output: output_tx.clone(),
                    users: users_tx.clone(),
                    users_wanted: users_wanted.clone(),
                    status: status.clone(),
                },
            );
        }
        play_microphone(&mut driver, input_rx.clone());
        match tokio::time::timeout(Duration::from_secs(20), driver.connect(connection)).await {
            Ok(Ok(())) => {}
            _ => {
                driver.leave();
                status.send_replace(Status::Failed);
                return Err(Error::ConnectionFailed);
            }
        }
        Ok(Self {
            driver,
            input,
            input_rx,
            output,
            users,
            users_wanted,
            status,
            muted: false,
        })
    }
    pub fn status(&self) -> Status {
        *self.status.borrow()
    }
    pub fn subscribe_status(&self) -> watch::Receiver<Status> {
        self.status.subscribe()
    }
    /// Submit one 20ms frame without blocking the audio callback.
    pub fn send_pcm(&self, samples: &[i16]) -> Result<(), Error> {
        if samples.len() != PCM_SAMPLES_PER_FRAME {
            return Err(Error::InvalidFrame);
        }
        if self.status() != Status::Connected {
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
    pub async fn receive_pcm(&mut self) -> Option<ReceivedPcm> {
        self.output.recv().await
    }
    pub fn try_receive_pcm(&mut self) -> Option<ReceivedPcm> {
        self.output.try_recv().ok()
    }
    /// Take the per-speaker frames for one playout tick. The mixed path is unaffected.
    pub async fn receive_pcm_per_user(&mut self) -> Option<Vec<ReceivedUserPcm>> {
        self.users_wanted.store(true, Ordering::Relaxed);
        self.users.recv().await
    }
    pub fn try_receive_pcm_per_user(&mut self) -> Option<Vec<ReceivedUserPcm>> {
        self.users_wanted.store(true, Ordering::Relaxed);
        self.users.try_recv().ok()
    }
    pub fn mute(&mut self, muted: bool) {
        if self.muted == muted {
            return;
        }
        self.muted = muted;
        self.driver.mute(muted);
        if muted {
            self.driver.stop();
            while self.input_rx.lock().unwrap().try_recv().is_ok() {}
        } else {
            play_microphone(&mut self.driver, self.input_rx.clone());
        }
    }
    pub fn shutdown(&mut self) {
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
    let mut mixed = vec![0_i64; PCM_SAMPLES_PER_FRAME];
    let mut any = false;
    for voice in voices {
        if voice.is_empty() {
            continue;
        }
        any = true;
        for (sum, sample) in mixed.iter_mut().zip(voice) {
            *sum += i64::from(*sample);
        }
    }
    any.then(|| {
        mixed
            .into_iter()
            .map(|s| s.clamp(i16::MIN as i64, i16::MAX as i64) as i16)
            .collect()
    })
}

// Per-speaker view of the same tick. SSRCs without audio are omitted.
fn split_tick<'a>(voices: impl Iterator<Item = (u32, &'a [i16])>) -> Vec<ReceivedUserPcm> {
    voices
        .filter(|(_, samples)| !samples.is_empty())
        .map(|(ssrc, samples)| ReceivedUserPcm {
            ssrc,
            samples: samples.to_vec(),
        })
        .collect()
}

fn play_microphone(driver: &mut Driver, rx: Arc<Mutex<Receiver<Vec<u8>>>>) {
    driver.play_only_input(
        RawAdapter::new(
            PcmReader {
                rx,
                pending: Vec::new(),
                offset: 0,
            },
            48_000,
            2,
        )
        .into(),
    );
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
    }
    #[test]
    fn splits_one_tick_into_per_user_frames_that_sum_to_the_mix() {
        let a = [1_000, -2_000, 30];
        let b = [500, 2_000, -10];
        let mixed = mix_tick([a.as_slice(), b.as_slice()].into_iter()).unwrap();
        let frames = split_tick([(7, a.as_slice()), (9, b.as_slice())].into_iter());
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
        let frames = split_tick([(7, a.as_slice()), (9, &[][..])].into_iter());
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].ssrc, 7);
        assert_eq!(frames[0].samples, vec![10, 20]);
        assert!(split_tick(std::iter::empty()).is_empty());
    }
    #[test]
    fn pcm_reader_preserves_bytes_and_fills_silence() {
        let (tx, rx) = mpsc::sync_channel(1);
        tx.send(vec![1, 2, 3, 4]).unwrap();
        let mut reader = PcmReader {
            rx: Arc::new(Mutex::new(rx)),
            pending: vec![],
            offset: 0,
        };
        let mut first = [0; 2];
        reader.read_exact(&mut first).unwrap();
        assert_eq!(first, [1, 2]);
        let mut second = [9; 4];
        reader.read_exact(&mut second).unwrap();
        assert_eq!(second, [3, 4, 0, 0]);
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
        };
        assert!(matches!(
            VoiceRuntime::connect(info).await,
            Err(Error::InvalidConnection)
        ));
    }
}
