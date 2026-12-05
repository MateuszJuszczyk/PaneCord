use super::*;
use crate::{
    driver::{
        tasks::error::{Error, Result},
        Channels,
        DecodeConfig,
        DecodeMode,
    },
    events::context_data::{RtpData, VoiceData},
};
use discortp::Packet;
use opus2::{Decoder as OpusDecoder, ErrorCode};
use serenity_voice_model::id::UserId;
use tracing::{error, warn};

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

                // Long gaps can move the packet to the front of the buffer in
                // store_packet. Smaller gaps are handled by the branch below.
                let new_seq: u16 = rtp.get_sequence().into();
                let missed_packets = new_seq.saturating_sub(self.playout_buffer.next_seq().0);
                out.decoded_voice = Some(self.decode_opus(opus, missed_packets)?);
            }
            out.packet = Some(RtpData {
                packet,
                payload_offset,
                payload_end_pad,
            });
        } else if should_decode {
            let mut audio = vec![0; self.decode_size.len()];
            let dest_samples = (&mut audio[..])
                .try_into()
                .expect("Decode logic will cap decode buffer size at i32::MAX.");
            let len = self.decoder.decode(&[], dest_samples, false)?;
            audio.truncate(2 * len);

            out.decoded_voice = Some(audio);
        }

        Ok(Some(out))
    }

    fn decode_opus(&mut self, data: &[u8], missed_packets: u16) -> Result<Vec<i16>> {
        let mut out = vec![0; self.decode_size.len()];

        for _ in 0..missed_packets {
            let dest_samples = (&mut out[..])
                .try_into()
                .expect("Decode logic will cap decode buffer size at i32::MAX.");
            if let Err(e) = self.decoder.decode(&[], dest_samples, false) {
                warn!("Issue while decoding for missed packet: {:?}.", e);
            }
        }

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
