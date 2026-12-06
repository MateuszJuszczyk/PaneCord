use pc_voice::{
    Mode, TransportKey,
    aead::{self, CounterEncoding, Receiver, SenderOwner},
    nack::{MAX_ATTEMPTS, MAX_HOLES, MAX_REPORT_BYTES as NACK_MAX_BYTES, NackRequests},
    playout::{MAX_BYTES, MAX_FRAMES, Playout, PlayoutFrame, RtpClock},
    transport_feedback::{HISTORY, MAX_REPORT_BYTES as TF_MAX_BYTES, TransportFeedback},
    video::{MIN_FRAGMENT_SIZE, VideoError, VideoStream},
    video_codec::VideoCodec,
    video_sps,
};
use std::borrow::Cow;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn range(&mut self, lo: u64, hi: u64) -> u64 {
        lo + (self.next() % (hi - lo + 1))
    }
}

#[test]
fn prop_aead_round_trip_and_64_packet_replay_window() {
    let mut rng = Rng(0xAEAD_0001);
    for (mode, enc) in [
        (Mode::Aes256GcmRtpSize, CounterEncoding::LittleEndian),
        (Mode::XChaCha20Poly1305RtpSize, CounterEncoding::BigEndian),
    ] {
        let key = TransportKey([0x42; 32]);
        let mut owner = SenderOwner::new();
        owner.install(1, mode, key.clone(), enc).unwrap();
        let mut rx = Receiver::new(mode, key, enc);

        let mut packets = Vec::new();
        for seq in 0..90u16 {
            let mut pkt = vec![0x80, 0x78];
            pkt.extend_from_slice(&seq.to_be_bytes());
            pkt.extend_from_slice(&(u32::from(seq) * 960).to_be_bytes());
            pkt.extend_from_slice(&0x1122_3344u32.to_be_bytes());
            pkt.extend_from_slice(&[0xAA, 0xBB, seq as u8]);
            let ct = owner.sender(1).unwrap().encrypt(&pkt).unwrap();
            packets.push((pkt, ct));
        }

        // Deliver in random permutation within a small reorder window; replays MUST fail.
        let mut delivered = vec![false; packets.len()];
        let mut highest: Option<usize> = None;
        for _ in 0..250 {
            let idx = rng.range(0, packets.len() as u64 - 1) as usize;
            let res = rx.decrypt(&packets[idx].1);
            let too_old = highest.is_some_and(|h| h >= idx && h - idx >= 64);
            if delivered[idx] || too_old {
                assert_eq!(res, Err(aead::Error::Replay));
            } else {
                assert_eq!(res.unwrap(), packets[idx].0);
                delivered[idx] = true;
                highest = Some(highest.map_or(idx, |h| h.max(idx)));
            }
        }
    }
}

/// Covers the H.265 `fragment_size == MIN_FRAGMENT_SIZE (3)` division-by-zero panic counterexample
/// and verifies sequence/timestamp atomicity on errors.
#[test]
fn prop_video_packetizer_never_panics_and_preserves_state_on_error() {
    let mut rng = Rng(0x71DE_0001);
    // Exact counterexample: H.265 with fragment_size = 3 previously panicked with divide-by-zero.
    let mut h265 = VideoStream::new(1, 96).with_codec(VideoCodec::H265);
    h265.fragment_size = MIN_FRAGMENT_SIZE;
    let mut out = Vec::new();
    assert_eq!(
        h265.packetize(&[0x26, 0x01, 0xAA, 0xBB], &mut out),
        Err(VideoError::FragmentSize)
    );
    assert!(out.is_empty());
    assert_eq!(h265.sequence, 0);
    assert_eq!(h265.timestamp, 0);

    for _ in 0..200 {
        let codec = if rng.next() & 1 == 0 {
            VideoCodec::H264
        } else {
            VideoCodec::H265
        };
        let mut stream = VideoStream::new(7, rng.range(0, 140) as u8).with_codec(codec);
        stream.fragment_size = rng.range(0, 1_300) as usize;
        let before = (stream.sequence, stream.timestamp);
        let len = rng.range(0, 4_096) as usize;
        let frame = vec![0x65u8; len];
        let mut pkts = Vec::new();
        match stream.packetize(&frame, &mut pkts) {
            Ok(count) => {
                assert_eq!(pkts.len(), count);
                assert_eq!(stream.sequence, before.0.wrapping_add(count as u16));
                if count > 0 {
                    assert_eq!(
                        stream.timestamp,
                        before.1.wrapping_add(stream.timestamp_step)
                    );
                }
            }
            Err(_) => {
                assert!(pkts.is_empty());
                assert_eq!((stream.sequence, stream.timestamp), before);
            }
        }
    }
}

/// Covers the `RtpClock::presentation` u64 > i64::MAX sign-wrap counterexample and Playout bounds.
#[test]
fn prop_rtp_clock_full_u64_and_playout_bounds() {
    let high = (i64::MAX as u64) + 123_456;
    let clock = RtpClock::anchor(1, 90_000, high, 90_000).unwrap();
    assert_eq!(clock.presentation(90_000), high);
    assert_eq!(clock.presentation(99_000), high + 100);
    assert_eq!(clock.presentation(81_000), high - 100);

    let mut rng = Rng(0x91A7_0001);
    let mut playout = Playout::new();
    let mut now = 1_000u64;
    for _ in 0..300 {
        now += rng.range(0, 40);
        let frame = PlayoutFrame {
            ssrc: rng.range(1, 2) as u32,
            timestamp: now as u32,
            data: vec![0; rng.range(1, 4096) as usize],
            keyframe: rng.range(0, 3) == 0,
            presentation: now.saturating_add(rng.range(0, 700)).saturating_sub(300),
        };
        let _ = playout.push(frame, now);
        assert!(playout.len() <= MAX_FRAMES);
        assert!(playout.bytes() <= MAX_BYTES);
        if rng.next() & 1 == 0 {
            let _ = playout.pop(now);
            assert!(playout.len() <= MAX_FRAMES);
            assert!(playout.bytes() <= MAX_BYTES);
        }
    }
}

/// Proves H.264 SPS normalization idempotence: normalize(normalize(x)) == Cow::Borrowed.
#[test]
fn prop_video_sps_normalization_idempotence() {
    let fixtures: &[&[u8]] = &[
        &[0x67, 0x42, 0x00, 0x1f, 0x95, 0xa8, 0x14, 0x01, 0x6e, 0x40],
        &[0x65, 0x88, 0x84, 0x21],
    ];
    for nal in fixtures {
        let once = video_sps::normalize_nal(nal).unwrap();
        let twice = video_sps::normalize_nal(&once).unwrap();
        assert!(matches!(twice, Cow::Borrowed(_)));
        assert_eq!(once.as_ref(), twice.as_ref());
    }
}

/// Proves NackRequests and TransportFeedback always respect wire size, history, and progress invariants.
#[test]
fn prop_nack_and_transport_feedback_bounds_and_progress() {
    let mut rng = Rng(0x4ACC_0001);
    let mut nack = NackRequests::new();
    let mut tf = TransportFeedback::new(0);
    let mut now = 0u64;

    for _ in 0..400 {
        now += rng.range(0, 25);
        let seq = rng.next() as u16;
        if rng.next() & 1 == 0 {
            nack.observe(seq, now);
        } else {
            nack.fill(seq);
        }
        assert!(nack.pending() <= MAX_HOLES);
        if let Some(report) = nack.nack(1, 2, now) {
            assert!(report.len() <= NACK_MAX_BYTES);
            assert!(report.requested >= 1);
            assert_eq!(report.packet().len(), report.len());
        }

        tf.receive(seq, now);
        assert!(tf.pending() <= HISTORY);
        let before = tf.pending();
        if let Some(report) = tf.report(1, now) {
            assert!(report.len() <= TF_MAX_BYTES);
            assert!(report.received + report.missing >= 1);
            assert!(tf.pending() < before);
            assert_eq!(report.body.len() % 4, 0);
        }
    }
    let _ = MAX_ATTEMPTS;
}
