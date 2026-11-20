//! Video codec identification and frame inspection. See docs/voice-video-codec.md.
//!
//! The packetizer and the receiver both need to answer two questions about a frame
//! without decoding it: is this a recovery point, and does it carry the parameter sets a
//! decoder needs before it can start. Both are answered from the Annex-B NAL headers.
//!
//! Only H.264 and H.265 are recognised. AV1 is not: its frame header is an OBU stream
//! rather than NAL units, and claiming to inspect it without parsing OBUs would be worse
//! than saying so.

/// The video codecs this client can inspect.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum VideoCodec {
    #[default]
    H264,
    H265,
}

impl VideoCodec {
    /// The codec a signalling payload names. Matching is case-insensitive because the
    /// name arrives from the server, not from this client.
    pub fn from_name(name: &str) -> Option<Self> {
        if name.eq_ignore_ascii_case("H264") {
            Some(Self::H264)
        } else if name.eq_ignore_ascii_case("H265") || name.eq_ignore_ascii_case("HEVC") {
            Some(Self::H265)
        } else {
            None
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::H264 => "H264",
            Self::H265 => "H265",
        }
    }

    /// The shortest NAL unit this codec can carry. An H.265 NAL header is two bytes, so a
    /// one-byte unit is a truncated start code rather than a picture.
    pub fn minimum_nal(self) -> usize {
        match self {
            Self::H264 => 1,
            Self::H265 => 2,
        }
    }

    /// Whether the frame contains an independently decodable picture. H.264 uses an IDR
    /// slice; H.265 accepts BLA and CRA as well, because both are recovery points.
    pub fn is_keyframe(self, frame: &[u8]) -> bool {
        self.units(frame).any(|nal| match self {
            Self::H264 => nal[0] & 0x1f == 5,
            Self::H265 => (16..=21).contains(&((nal[0] >> 1) & 0x3f)),
        })
    }

    /// Whether the frame carries every parameter set a decoder needs to start. H.264 needs
    /// an SPS and a PPS; H.265 also needs a VPS.
    pub fn has_parameter_sets(self, frame: &[u8]) -> bool {
        let mut found = 0u8;
        for nal in self.units(frame) {
            match self {
                Self::H264 => match nal[0] & 0x1f {
                    7 => found |= 1,
                    8 => found |= 2,
                    _ => {}
                },
                Self::H265 => match (nal[0] >> 1) & 0x3f {
                    32 => found |= 4,
                    33 => found |= 1,
                    34 => found |= 2,
                    _ => {}
                },
            }
        }
        found == if self == Self::H265 { 7 } else { 3 }
    }

    /// The units a frame carries, for inspection. A frame with no start code is
    /// one unit, which is how a single-unit RTP payload arrives; [`Self::nals`]
    /// alone would report nothing and a keyframe sent as one packet would go
    /// unrecognised.
    fn units(self, frame: &[u8]) -> impl Iterator<Item = &[u8]> {
        let mut nals = self.nals(frame).peekable();
        let bare = nals.peek().is_none().then_some(frame);
        let minimum = self.minimum_nal();
        nals.chain(bare.into_iter().filter(move |unit| unit.len() >= minimum))
    }

    /// Every NAL unit in an Annex-B frame, without its start code. A unit shorter than
    /// [`Self::minimum_nal`] is skipped rather than yielded, so a truncated tail cannot be
    /// mistaken for a picture.
    pub fn nals(self, frame: &[u8]) -> impl Iterator<Item = &[u8]> {
        let minimum = self.minimum_nal();
        let mut at = 0;
        std::iter::from_fn(move || {
            while let Some((start, size)) = start_code(frame, at) {
                let nal = start + size;
                at = start_code(frame, nal).map_or(frame.len(), |(end, _)| end);
                if at - nal >= minimum {
                    return Some(&frame[nal..at]);
                }
            }
            None
        })
    }
}

/// The next Annex-B start code at or after `at`, as `(offset, length)`. A four-byte code
/// is checked first so a `00 00 00 01` is not read as a three-byte code preceded by a
/// stray zero.
fn start_code(frame: &[u8], mut at: usize) -> Option<(usize, usize)> {
    while at + 3 <= frame.len() {
        if frame[at..].starts_with(&[0, 0, 0, 1]) {
            return Some((at, 4));
        }
        if frame[at..].starts_with(&[0, 0, 1]) {
            return Some((at, 3));
        }
        at += 1;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An Annex-B frame from NAL payloads, using a four-byte start code for each.
    fn frame(nals: &[&[u8]]) -> Vec<u8> {
        let mut out = Vec::new();
        for nal in nals {
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(nal);
        }
        out
    }

    #[test]
    fn codec_names_are_case_insensitive() {
        assert_eq!(VideoCodec::from_name("H264"), Some(VideoCodec::H264));
        assert_eq!(VideoCodec::from_name("h264"), Some(VideoCodec::H264));
        assert_eq!(VideoCodec::from_name("H265"), Some(VideoCodec::H265));
        assert_eq!(VideoCodec::from_name("hevc"), Some(VideoCodec::H265));
        assert_eq!(VideoCodec::from_name("AV1"), None);
        assert_eq!(VideoCodec::from_name("AV1X"), None);
        assert_eq!(VideoCodec::from_name(""), None);
        assert_eq!(VideoCodec::default(), VideoCodec::H264);
        assert_eq!(VideoCodec::H265.name(), "H265");
    }

    #[test]
    fn an_h264_keyframe_is_an_idr_slice() {
        let idr = frame(&[&[0x65, 0x88]]);
        let predicted = frame(&[&[0x41, 0x9a]]);
        assert!(VideoCodec::H264.is_keyframe(&idr));
        assert!(!VideoCodec::H264.is_keyframe(&predicted));
        assert!(!VideoCodec::H264.is_keyframe(&[]));
        // A parameter set is not a picture.
        assert!(!VideoCodec::H264.is_keyframe(&frame(&[&[0x67, 0x42]])));
    }

    #[test]
    fn an_h265_keyframe_is_a_bla_or_cra_picture() {
        // nal_unit_type is bits 1..7 of the first byte.
        for kind in 16u8..=21 {
            let nal = [(kind << 1) & 0x7e, 0x01];
            assert!(VideoCodec::H265.is_keyframe(&frame(&[&nal])), "type {kind}");
        }
        // A trailing picture (type 1) is not a recovery point.
        assert!(!VideoCodec::H265.is_keyframe(&frame(&[&[0x02, 0x01]])));
        // Nor is a VPS.
        assert!(!VideoCodec::H265.is_keyframe(&frame(&[&[0x40, 0x01]])));
    }

    #[test]
    fn parameter_sets_are_counted_per_codec() {
        let h264 = frame(&[&[0x67, 0x42], &[0x68, 0xce], &[0x65, 0x88]]);
        assert!(VideoCodec::H264.has_parameter_sets(&h264));
        // A PPS without an SPS is not enough.
        assert!(!VideoCodec::H264.has_parameter_sets(&frame(&[&[0x68, 0xce]])));
        // H.265 also needs a VPS.
        let h265 = frame(&[&[0x40, 0x01], &[0x42, 0x01], &[0x44, 0x01]]);
        assert!(VideoCodec::H265.has_parameter_sets(&h265));
        assert!(!VideoCodec::H265.has_parameter_sets(&frame(&[&[0x42, 0x01], &[0x44, 0x01]])));
        // The H.264 reading of an H.265 frame is not the H.265 reading.
        assert!(!VideoCodec::H264.has_parameter_sets(&h265));
    }

    #[test]
    fn a_truncated_hevc_parameter_set_cannot_read_into_the_next_nal() {
        // The first unit is one byte, which is shorter than an H.265 NAL header.
        let bytes = [0, 0, 0, 1, 0x42, 0, 0, 0, 1, 0x26, 0x01, 0x07, 0x07];
        let nals: Vec<_> = VideoCodec::H265.nals(&bytes).collect();
        assert_eq!(nals, [&[0x26, 0x01, 0x07, 0x07][..]]);
        assert!(!VideoCodec::H265.has_parameter_sets(&bytes));
        // The same bytes read as H.264 keep the one-byte unit, which is a valid NAL there.
        let h264: Vec<_> = VideoCodec::H264.nals(&bytes).collect();
        assert_eq!(h264.len(), 2);
        assert_eq!(h264[0], &[0x42]);
    }

    #[test]
    fn start_codes_of_both_lengths_are_found() {
        let mut bytes = vec![0, 0, 1, 0x67, 0x42];
        bytes.extend_from_slice(&[0, 0, 0, 1, 0x68, 0xce]);
        let nals: Vec<_> = VideoCodec::H264.nals(&bytes).collect();
        assert_eq!(nals, [&[0x67, 0x42][..], &[0x68, 0xce][..]]);
        // A four-byte code is not read as a three-byte code plus a stray zero.
        let bytes = [0, 0, 0, 1, 0x65, 0x88];
        let nals: Vec<_> = VideoCodec::H264.nals(&bytes).collect();
        assert_eq!(nals, [&[0x65, 0x88][..]]);
    }

    #[test]
    fn a_frame_without_a_start_code_has_no_nals() {
        assert_eq!(VideoCodec::H264.nals(&[0x65, 0x88]).count(), 0);
        assert_eq!(VideoCodec::H264.nals(&[]).count(), 0);
        // A start code with nothing after it yields nothing.
        assert_eq!(VideoCodec::H264.nals(&[0, 0, 0, 1]).count(), 0);
    }

    #[test]
    fn a_single_unit_frame_is_inspected_without_a_start_code() {
        // A single-unit RTP payload arrives bare, so a keyframe sent as one packet
        // must still be recognised; `nals` alone reports nothing for it.
        assert!(VideoCodec::H264.is_keyframe(&[0x65, 0x88]));
        assert!(!VideoCodec::H264.is_keyframe(&[0x41, 0x9a]));
        // H.265 needs both header bytes, so a one-byte unit is not a picture.
        assert!(VideoCodec::H265.is_keyframe(&[0x26, 0x01, 0x88]));
        assert!(!VideoCodec::H265.is_keyframe(&[0x26]));
        // One unit cannot carry both parameter sets, so a bare frame never has
        // them; the check still reads the unit rather than reporting nothing.
        assert!(!VideoCodec::H264.has_parameter_sets(&[0x67, 0x42]));
        assert!(!VideoCodec::H265.has_parameter_sets(&[0x40, 0x01]));
    }

    #[test]
    fn a_length_prefixed_frame_is_not_mistaken_for_annex_b() {
        // The encoder emits length-prefixed NAL units, so a frame that was never converted
        // must not report a keyframe just because a length byte looks like a NAL header.
        let bytes = [0, 0, 0, 2, 0x65, 0x88];
        assert!(!VideoCodec::H264.is_keyframe(&bytes));
        assert_eq!(VideoCodec::H264.nals(&bytes).count(), 0);
    }
}
