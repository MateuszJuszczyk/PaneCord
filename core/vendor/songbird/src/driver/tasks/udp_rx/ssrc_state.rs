use super::*;
use crate::{
    driver::{
        tasks::error::{Error, Result},
        Channels, DecodeConfig, DecodeMode,
    },
    events::context_data::{RtpData, VoiceData},
};
use discortp::Packet;
use opus2::{Decoder as OpusDecoder, ErrorCode};
use serenity_voice_model::id::UserId;
use tracing::error;

#[derive(Debug)]
pub struct SsrcState {
    playout_buffer: PlayoutBuffer,
    source: Option<Arc<UserId>>,
    decoder: OpusDecoder,
    decode_size: PacketDecodeSize,
    pub(crate) prune_time: Instant,
    channels: Channels,
}

impl SsrcState {
    pub fn new(pkt: &RtpPacket<'_>, source: Option<Arc<UserId>>, config: &Config) -> Self {
        let playout_capacity = config.playout_buffer_length.get() + config.playout_spike_length;
        let (sample_rate, channels) = match config.decode_mode {
            DecodeMode::Decode(config) => (config.sample_rate, config.channels),
            DecodeMode::Decrypt | DecodeMode::Pass => Default::default(),
        };

        Self {
            playout_buffer: PlayoutBuffer::new(usize::from(playout_capacity), pkt.get_sequence().0),
            source,
            decoder: OpusDecoder::new(sample_rate.into(), channels.into())
                .expect("Failed to create new Opus decoder for source."),
            decode_size: PacketDecodeSize::TwentyMillis,
            prune_time: Instant::now() + config.decode_state_timeout.into(),
            channels,
        }
    }

    pub fn has_source(&self, source: Option<&Arc<UserId>>) -> bool {
        match (self.source.as_ref(), source) {
            (Some(current), Some(source)) => Arc::ptr_eq(current, source),
            (None, None) => true,
            _ => false,
        }
    }

    pub fn reconfigure_decoder(&mut self, config: DecodeConfig) {
        self.decoder = OpusDecoder::new(config.sample_rate.into(), config.channels.into())
            .expect("Failed to create new Opus decoder for source.");

        self.channels = config.channels;
    }

    pub fn store_packet(&mut self, packet: StoredPacket, config: &Config) {
        self.playout_buffer.store_packet(packet, config);
    }

    pub fn refresh_timer(&mut self, state_timeout: Duration) {
        self.prune_time = Instant::now() + state_timeout;
    }

    pub fn get_voice_tick(&mut self, config: &Config) -> Result<Option<VoiceData>> {
        // Acquire a packet from the playout buffer:
        // Update nexts, lasts...
        // different cases: null packet who we want to decode as a miss, and packet who we must ignore temporarily.
        let m_pkt = self.playout_buffer.fetch_packet(config);
        let pkt = match m_pkt {
            PacketLookup::Packet(packet) => Some(packet),
            PacketLookup::MissedPacket => None,
            PacketLookup::Filling => return Ok(None),
        };

        let mut out = VoiceData {
            user_id: self.source.as_deref().copied(),
            packet: None,
            decoded_voice: None,
        };

        let should_decode = config.decode_mode.should_decode();
        if let Some(StoredPacket {
            packet,
            decrypted,
            payload_offset,
            payload_end_pad,
        }) = pkt
        {
            if should_decode && decrypted {
                let rtp = RtpPacket::new(&packet).unwrap();
                let payload = rtp.payload();
                let opus_end = payload.len().saturating_sub(payload_end_pad);
                let opus = payload
                    .get(payload_offset..opus_end)
                    .ok_or(Error::IllegalVoicePacket)?;

                // fetch_packet has already advanced the sequence, including at
                // rollover. Only MissedPacket calls for loss concealment.
                out.decoded_voice = Some(self.decode_opus(opus)?);
            }
            out.packet = Some(RtpData {
                packet,
                payload_offset,
                payload_end_pad,
            });
        } else if let DecodeMode::Decode(decode) = config.decode_mode {
            // A missing playout tick is 20 ms, even if an earlier long
            // packet grew the decode buffer.
            let samples = u32::from(decode.sample_rate) as usize / AUDIO_FRAME_RATE;
            let mut audio = vec![0; self.channels.channels() * samples];
            let len = self.decoder.decode(&[], &mut audio, false)?;
            audio.truncate(self.channels.channels() * len);
            out.decoded_voice = Some(audio);
        }

        Ok(Some(out))
    }

    fn decode_opus(&mut self, data: &[u8]) -> Result<Vec<i16>> {
        let mut out = vec![0; self.decode_size.len()];

        // Most senders use 20 ms frames, but larger Opus frames are valid too.
        loop {
            match self.decoder.decode(data, &mut out, false) {
                Ok(audio_len) => {
                    out.truncate(self.channels.channels() * audio_len);
                    return Ok(out);
                },
                Err(e)
                    if e.code() == ErrorCode::BufferTooSmall && self.decode_size.can_bump_up() =>
                {
                    self.decode_size = self.decode_size.bump_up();
                    out.resize(self.decode_size.len(), 0);
                },
                Err(e) if e.code() == ErrorCode::BufferTooSmall => {
                    error!("Received packet larger than Opus standard maximum,");
                    return Err(Error::IllegalVoicePacket);
                },
                Err(e) => {
                    error!("Failed to decode received packet: {:?}.", e);
                    return Err(e.into());
                },
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use bytes::Bytes;
    use std::num::NonZeroU8;

    #[test]
    fn playout_survives_sequence_wrap_and_conceals_only_real_losses() {
        let mut encoder =
            opus2::Encoder::new(48000, opus2::Channels::Stereo, opus2::Application::Audio).unwrap();
        let mut packets = Vec::new();
        for n in 0..5 {
            let pcm: [i16; STEREO_FRAME_SIZE] = std::array::from_fn(|i| {
                let phase = (n * MONO_FRAME_SIZE + i / 2) as f32 * std::f32::consts::TAU / 100.0;
                (phase.sin() * 12000.0) as i16
            });
            let mut opus = [0; 1200];
            let len = encoder.encode(&pcm, &mut opus).unwrap();
            packets.push(opus[..len].to_vec());
        }

        for channels in [Channels::Stereo, Channels::Mono] {
            let config = Config::default().decode_mode(DecodeMode::Decode(DecodeConfig::new(
                channels,
                crate::driver::SampleRate::Hz48000,
            )));
            let mut reference = OpusDecoder::new(48000, channels.into()).unwrap();
            let mut state = None;
            // 65534, 65535, 0, (lost 1), 2. Only the gap needs concealment.
            for index in [0u16, 1, 2, 4] {
                let mut packet = vec![0x80, 120];
                packet.extend_from_slice(&65534u16.wrapping_add(index).to_be_bytes());
                packet
                    .extend_from_slice(&(u32::from(index) * MONO_FRAME_SIZE as u32).to_be_bytes());
                packet.extend_from_slice(&7u32.to_be_bytes());
                packet.extend_from_slice(&packets[usize::from(index)]);
                let rtp = RtpPacket::new(&packet).unwrap();
                let state = state.get_or_insert_with(|| SsrcState::new(&rtp, None, &config));
                state.store_packet(
                    StoredPacket {
                        packet: Bytes::from(packet),
                        decrypted: true,
                        payload_offset: 0,
                        payload_end_pad: 0,
                    },
                    &config,
                );
            }
            let mut state = state.unwrap();
            for (index, opus) in packets.iter().enumerate() {
                let voice = state.get_voice_tick(&config).unwrap().unwrap();
                assert_eq!(voice.packet.is_none(), index == 3);
                let mut expected = vec![0; channels.channels() * MONO_FRAME_SIZE];
                let input = if index == 3 { &[][..] } else { opus.as_slice() };
                assert_eq!(
                    reference.decode(input, &mut expected, false).unwrap(),
                    MONO_FRAME_SIZE
                );
                let actual = voice.decoded_voice.unwrap();
                assert_eq!(actual.len(), expected.len());
                assert!(
                    actual == expected,
                    "divergent playout at frame {index} for {channels:?}"
                );
            }
        }
    }

    #[test]
    fn playout_decodes_only_the_opus_payload_and_carries_its_sender() {
        let config = Config::default()
            .playout_buffer_length(NonZeroU8::new(1).unwrap())
            .decode_mode(DecodeMode::Decode(DecodeConfig::new(
                Channels::Stereo,
                crate::driver::SampleRate::Hz48000,
            )));
        let mut bytes = vec![0x90, 120, 0, 1, 0, 0, 0, 1, 0, 0, 0, 7];
        let extension = [0xbe, 0xde, 0, 1, 0x10, 0x42, 0, 0];
        let trailer = [0x9b; 32];
        bytes.extend(extension);
        bytes.extend(SILENT_FRAME);
        bytes.extend(trailer);
        let packet = Bytes::from(bytes);
        let rtp = RtpPacket::new(&packet).unwrap();
        let source = Arc::new(UserId(42));
        let mut state = SsrcState::new(&rtp, Some(source.clone()), &config);
        state.store_packet(
            StoredPacket {
                packet,
                decrypted: true,
                payload_offset: extension.len(),
                payload_end_pad: trailer.len(),
            },
            &config,
        );

        let voice = state.get_voice_tick(&config).unwrap().unwrap();
        let pcm = voice.decoded_voice.unwrap();
        assert_eq!(voice.user_id, Some(UserId(42)));
        assert_eq!(pcm, vec![0; STEREO_FRAME_SIZE]);
        assert!(state.has_source(Some(&source)));
        assert!(!state.has_source(Some(&Arc::new(UserId(42)))));
    }
}
