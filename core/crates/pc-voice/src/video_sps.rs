//! H.264 sequence parameter set normalization for the video send path.
//!
//! A receiver that rewrites the VUI of an SPS it is about to forward invalidates
//! the authentication tag of the frame that carried it, so the sender normalizes
//! the SPS first: the VUI is reduced to the bitstream-restriction fields with
//! `max_num_reorder_frames` forced to zero and `max_dec_frame_buffering` forced to
//! the SPS's own `max_num_ref_frames`. A later rewrite then has nothing left to
//! change and the tag still verifies.
//!
//! The parser follows H.264 §7.3.2.1 (sequence parameter set syntax) and §E.1
//! (RBSP trailing bits and emulation prevention). It is deliberately strict: an
//! SPS it cannot fully account for is an error rather than a guess, because a
//! half-rewritten parameter set is worse than an unrewritten one.
use std::borrow::Cow;

/// Largest frame accepted, in bytes.
pub const MAX_FRAME: usize = 2 * 1024 * 1024;
/// Largest SPS payload accepted, in bytes, before unescaping.
pub const MAX_SPS: usize = 4_096;
/// Largest number of NAL units one frame may carry.
pub const MAX_NAL_UNITS: usize = 2_048;

/// SPS NAL unit type.
const SPS: u8 = 7;

/// Why a frame could not be normalized.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SpsError {
    /// The frame is larger than [`MAX_FRAME`].
    FrameSize,
    /// The frame carries more than [`MAX_NAL_UNITS`] NAL units.
    NalCount,
    /// A NAL unit is empty, has its forbidden bit set, or has an unknown type.
    NalUnit,
    /// The SPS payload is empty or larger than [`MAX_SPS`].
    SpsSize,
    /// The SPS bitstream does not parse as a sequence parameter set.
    Bitstream,
}

/// Rewrite every SPS in an Annex-B frame so a receive-side VUI rewrite is a
/// no-op. Returns the input unchanged when the frame carries no SPS, or when its
/// SPS already has the normalized VUI.
///
/// The frame must begin with a start code; a bare NAL unit goes through
/// [`normalize_nal`] instead.
pub fn normalize(frame: &[u8]) -> Result<Cow<'_, [u8]>, SpsError> {
    if frame.len() > MAX_FRAME {
        return Err(SpsError::FrameSize);
    }
    let mut starts = Vec::new();
    let mut at = 0;
    while at + 3 <= frame.len() {
        let size = if frame[at..].starts_with(&[0, 0, 0, 1]) {
            4
        } else if frame[at..].starts_with(&[0, 0, 1]) {
            3
        } else {
            at += 1;
            continue;
        };
        if starts.len() == MAX_NAL_UNITS {
            return Err(SpsError::NalCount);
        }
        starts.push((at, at + size));
        at += size;
    }
    if starts.first().is_none_or(|&(start, _)| start != 0) {
        return Err(SpsError::NalUnit);
    }
    let mut output = Vec::new();
    let mut copied = 0;
    for (index, &(_, start)) in starts.iter().enumerate() {
        let end = starts
            .get(index + 1)
            .map_or(frame.len(), |&(start, _)| start);
        let nal = &frame[start..end];
        if nal.is_empty() || nal[0] & 0x80 != 0 || !(1..=23).contains(&(nal[0] & 0x1f)) {
            return Err(SpsError::NalUnit);
        }
        if nal[0] & 0x1f == SPS
            && let Some(rewritten) = rewrite(&nal[1..])?
        {
            output.extend_from_slice(&frame[copied..start + 1]);
            output.extend_from_slice(&rewritten);
            copied = end;
            if output.len() > MAX_FRAME {
                return Err(SpsError::FrameSize);
            }
        }
    }
    if copied == 0 {
        return Ok(Cow::Borrowed(frame));
    }
    output.extend_from_slice(&frame[copied..]);
    if output.len() > MAX_FRAME {
        return Err(SpsError::FrameSize);
    }
    Ok(Cow::Owned(output))
}

/// Rewrite one bare NAL unit, without a start code. A NAL unit that is not an
/// SPS is returned unchanged.
pub fn normalize_nal(nal: &[u8]) -> Result<Cow<'_, [u8]>, SpsError> {
    if nal.len() > MAX_FRAME {
        return Err(SpsError::FrameSize);
    }
    let Some(&header) = nal.first() else {
        return Err(SpsError::NalUnit);
    };
    if header & 0x80 != 0 || !(1..=23).contains(&(header & 0x1f)) {
        return Err(SpsError::NalUnit);
    }
    if header & 0x1f != SPS {
        return Ok(Cow::Borrowed(nal));
    }
    let Some(rewritten) = rewrite(&nal[1..])? else {
        return Ok(Cow::Borrowed(nal));
    };
    let mut output = Vec::with_capacity(1 + rewritten.len());
    output.push(header);
    output.extend_from_slice(&rewritten);
    if output.len() > MAX_FRAME {
        return Err(SpsError::FrameSize);
    }
    Ok(Cow::Owned(output))
}

/// A bit reader over an unescaped RBSP, with the trailing bits already removed.
struct Bits {
    data: Vec<bool>,
    at: usize,
}
impl Bits {
    fn read(&mut self, count: usize) -> Result<u32, SpsError> {
        if count > 32 || count > self.data.len().saturating_sub(self.at) {
            return Err(SpsError::Bitstream);
        }
        let mut value = 0;
        for _ in 0..count {
            value = (value << 1) | u32::from(self.data[self.at]);
            self.at += 1;
        }
        Ok(value)
    }
    fn flag(&mut self) -> Result<bool, SpsError> {
        Ok(self.read(1)? != 0)
    }
    /// Unsigned Exp-Golomb, §9.1.
    fn ue(&mut self) -> Result<u32, SpsError> {
        let mut zeros = 0;
        while !self.flag()? {
            zeros += 1;
            if zeros > 31 {
                return Err(SpsError::Bitstream);
            }
        }
        Ok(((1u32 << zeros) - 1) + self.read(zeros)?)
    }
    /// Signed Exp-Golomb, §9.1.1.
    fn se(&mut self) -> Result<i64, SpsError> {
        let code = i64::from(self.ue()?);
        Ok(if code & 1 == 0 {
            -(code / 2)
        } else {
            (code + 1) / 2
        })
    }
    /// `hrd_parameters`, §E.1.2.
    fn hrd(&mut self) -> Result<(), SpsError> {
        let count = self.ue()?;
        if count > 31 {
            return Err(SpsError::Bitstream);
        }
        self.read(8)?;
        for _ in 0..=count {
            self.ue()?;
            self.ue()?;
            self.read(1)?;
        }
        self.read(20)?;
        Ok(())
    }
}

/// Append an unsigned Exp-Golomb code, §9.1.
fn ue(bits: &mut Vec<bool>, value: u32) {
    let code = u64::from(value) + 1;
    let width = 64 - code.leading_zeros();
    bits.extend(std::iter::repeat_n(false, width as usize - 1));
    bits.extend((0..width).rev().map(|shift| code & (1 << shift) != 0));
}

/// The bitstream-restriction fields, with reordering disabled and the buffer
/// sized to the SPS's own reference count.
fn restrictions(bits: &mut Vec<bool>, refs: u32) {
    bits.push(true); // motion_vectors_over_pic_boundaries_flag
    for value in [2, 1, 16, 16, 0, refs] {
        ue(bits, value);
    }
}

/// Rewrite the VUI of one SPS payload, without its NAL header byte. Returns
/// `None` when the VUI is already normalized.
fn rewrite(escaped: &[u8]) -> Result<Option<Vec<u8>>, SpsError> {
    if escaped.is_empty() || escaped.len() > MAX_SPS {
        return Err(SpsError::SpsSize);
    }
    let mut bytes = Vec::with_capacity(escaped.len());
    let mut zeros = 0;
    for (index, &byte) in escaped.iter().enumerate() {
        if zeros == 2 && byte == 3 {
            if escaped.get(index + 1).is_none_or(|&next| next > 3) {
                return Err(SpsError::Bitstream);
            }
            zeros = 0;
            continue;
        }
        bytes.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    let mut bits = Bits {
        data: bytes
            .iter()
            .flat_map(|byte| (0..8).rev().map(move |bit| byte & (1 << bit) != 0))
            .collect(),
        at: 0,
    };
    // Exclude rbsp_stop_one_bit and the zero padding from the parser's input.
    let stop = bits
        .data
        .iter()
        .rposition(|&bit| bit)
        .ok_or(SpsError::Bitstream)?;
    bits.data.truncate(stop);
    let profile = bits.read(8)?;
    bits.read(16)?;
    if bits.ue()? > 31 {
        return Err(SpsError::Bitstream);
    }
    if matches!(
        profile,
        100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135
    ) {
        let chroma = bits.ue()?;
        if chroma > 3 {
            return Err(SpsError::Bitstream);
        }
        if chroma == 3 {
            bits.read(1)?;
        }
        if bits.ue()? > 6 || bits.ue()? > 6 {
            return Err(SpsError::Bitstream);
        }
        bits.read(1)?;
        if bits.flag()? {
            for index in 0..if chroma == 3 { 12 } else { 8 } {
                if bits.flag()? {
                    let mut last = 8i64;
                    let mut next = 8i64;
                    for _ in 0..if index < 6 { 16 } else { 64 } {
                        if next != 0 {
                            next = (last + bits.se()?).rem_euclid(256);
                        }
                        if next != 0 {
                            last = next;
                        }
                    }
                }
            }
        }
    } else if !matches!(profile, 66 | 77 | 88) {
        return Err(SpsError::Bitstream);
    }
    if bits.ue()? > 12 {
        return Err(SpsError::Bitstream);
    }
    match bits.ue()? {
        0 => {
            if bits.ue()? > 12 {
                return Err(SpsError::Bitstream);
            }
        }
        1 => {
            bits.read(1)?;
            bits.se()?;
            bits.se()?;
            let cycle = bits.ue()?;
            if cycle > 255 {
                return Err(SpsError::Bitstream);
            }
            for _ in 0..cycle {
                bits.se()?;
            }
        }
        2 => {}
        _ => return Err(SpsError::Bitstream),
    }
    let refs = bits.ue()?;
    if refs > 16 {
        return Err(SpsError::Bitstream);
    }
    bits.read(1)?;
    bits.ue()?;
    bits.ue()?;
    if !bits.flag()? {
        bits.read(1)?;
    }
    bits.read(1)?;
    if bits.flag()? {
        for _ in 0..4 {
            bits.ue()?;
        }
    }
    let mut start = bits.at;
    let mut replacement = vec![true];
    if bits.flag()? {
        if bits.flag()? && bits.read(8)? == 255 {
            bits.read(32)?;
        }
        if bits.flag()? {
            bits.read(1)?;
        }
        if bits.flag()? {
            bits.read(4)?;
            if bits.flag()? {
                bits.read(24)?;
            }
        }
        if bits.flag()? {
            bits.ue()?;
            bits.ue()?;
        }
        if bits.flag()? {
            bits.read(32)?;
            bits.read(32)?;
            bits.read(1)?;
        }
        let nal_hrd = bits.flag()?;
        if nal_hrd {
            bits.hrd()?;
        }
        let vcl_hrd = bits.flag()?;
        if vcl_hrd {
            bits.hrd()?;
        }
        if nal_hrd || vcl_hrd {
            bits.read(1)?;
        }
        bits.read(1)?;
        start = bits.at;
        if bits.flag()? {
            bits.read(1)?;
            for _ in 0..4 {
                bits.ue()?;
            }
            let values_start = bits.at;
            let reorder = bits.ue()?;
            let buffering = bits.ue()?;
            if bits.at != bits.data.len() {
                return Err(SpsError::Bitstream);
            }
            if reorder == 0 && buffering <= refs {
                return Ok(None);
            }
            start = values_start;
            replacement.clear();
            ue(&mut replacement, 0);
            ue(&mut replacement, refs);
        } else {
            restrictions(&mut replacement, refs);
        }
    } else {
        replacement.extend([false; 8]);
        replacement.push(true);
        restrictions(&mut replacement, refs);
    }
    if bits.at != bits.data.len() {
        return Err(SpsError::Bitstream);
    }
    bits.data.truncate(start);
    bits.data.extend(replacement);
    bits.data.push(true);
    let mut result = Vec::new();
    zeros = 0;
    for chunk in bits.data.chunks(8) {
        let byte = chunk
            .iter()
            .enumerate()
            .fold(0, |value, (i, &bit)| value | (u8::from(bit) << (7 - i)));
        if zeros == 2 && byte <= 3 {
            result.push(3);
            zeros = 0;
        }
        result.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    Ok(Some(result))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A bit writer, so a fixture can be described field by field instead of as
    /// a hand-computed byte string.
    struct Writer {
        bits: Vec<bool>,
    }
    impl Writer {
        fn new() -> Self {
            Self { bits: Vec::new() }
        }
        fn put(&mut self, value: u32, count: usize) -> &mut Self {
            for shift in (0..count).rev() {
                self.bits.push(value & (1 << shift) != 0);
            }
            self
        }
        fn ue(&mut self, value: u32) -> &mut Self {
            ue(&mut self.bits, value);
            self
        }
        /// Append the stop bit and zero padding, then pack to bytes.
        fn finish(&self) -> Vec<u8> {
            let mut bits = self.bits.clone();
            bits.push(true);
            while !bits.len().is_multiple_of(8) {
                bits.push(false);
            }
            bits.chunks(8)
                .map(|chunk| {
                    chunk
                        .iter()
                        .enumerate()
                        .fold(0, |value, (i, &bit)| value | (u8::from(bit) << (7 - i)))
                })
                .collect()
        }
    }

    /// A baseline SPS with a VUI that carries a bitstream restriction asking for
    /// reordering, which is exactly what has to be rewritten.
    fn sps_with_reordering(reorder: u32, buffering: u32, refs: u32) -> Vec<u8> {
        let mut w = Writer::new();
        w.put(66, 8) // profile_idc: baseline
            .put(0, 8) // constraint flags
            .put(0, 8) // reserved
            .ue(30) // level_idc
            .ue(0) // log2_max_frame_num_minus4
            .ue(0) // pic_order_cnt_type
            .ue(4) // log2_max_pic_order_cnt_lsb_minus4
            .ue(refs) // max_num_ref_frames
            .put(0, 1) // gaps_in_frame_num_value_allowed_flag
            .ue(119) // pic_width_in_mbs_minus1
            .ue(67) // pic_height_in_map_units_minus1
            .put(1, 1) // frame_mbs_only_flag
            .put(1, 1) // direct_8x8_inference_flag
            .put(0, 1) // frame_cropping_flag
            .put(1, 1) // vui_parameters_present_flag
            .put(0, 1) // aspect_ratio_info_present_flag
            .put(0, 1) // overscan_info_present_flag
            .put(0, 1) // video_signal_type_present_flag
            .put(0, 1) // chroma_loc_info_present_flag
            .put(0, 1) // timing_info_present_flag
            .put(0, 1) // nal_hrd_parameters_present_flag
            .put(0, 1) // vcl_hrd_parameters_present_flag
            .put(0, 1) // pic_struct_present_flag
            .put(1, 1) // bitstream_restriction_flag
            .put(1, 1) // motion_vectors_over_pic_boundaries_flag
            .ue(2) // max_bytes_per_pic_denom
            .ue(1) // max_bits_per_mb_denom
            .ue(16) // log2_max_mv_length_horizontal
            .ue(16) // log2_max_mv_length_vertical
            .ue(reorder) // max_num_reorder_frames
            .ue(buffering); // max_dec_frame_buffering
        w.finish()
    }

    /// The same SPS with no VUI at all, so the whole VUI has to be synthesized.
    fn sps_without_vui(refs: u32) -> Vec<u8> {
        let mut w = Writer::new();
        w.put(66, 8)
            .put(0, 8)
            .put(0, 8)
            .ue(30)
            .ue(0)
            .ue(0)
            .ue(4)
            .ue(refs)
            .put(0, 1)
            .ue(119)
            .ue(67)
            .put(1, 1)
            .put(1, 1)
            .put(0, 1)
            .put(0, 1); // vui_parameters_present_flag
        w.finish()
    }

    /// Read back the two fields the rewrite is responsible for.
    fn read_restriction(payload: &[u8]) -> (u32, u32) {
        let mut bits = Bits {
            data: payload
                .iter()
                .flat_map(|byte| (0..8).rev().map(move |bit| byte & (1 << bit) != 0))
                .collect(),
            at: 0,
        };
        let stop = bits.data.iter().rposition(|&bit| bit).unwrap();
        bits.data.truncate(stop);
        bits.read(8).unwrap(); // profile_idc
        bits.read(16).unwrap(); // constraint flags and reserved
        bits.ue().unwrap(); // level_idc
        bits.ue().unwrap(); // log2_max_frame_num_minus4
        bits.ue().unwrap(); // pic_order_cnt_type
        bits.ue().unwrap(); // log2_max_pic_order_cnt_lsb_minus4
        bits.ue().unwrap(); // max_num_ref_frames
        bits.read(1).unwrap(); // gaps_in_frame_num_value_allowed_flag
        bits.ue().unwrap(); // pic_width_in_mbs_minus1
        bits.ue().unwrap(); // pic_height_in_map_units_minus1
        for _ in 0..14 {
            // frame_mbs_only, direct_8x8_inference, frame_cropping, vui_present,
            // then the eight VUI presence flags, then bitstream_restriction and
            // motion_vectors_over_pic_boundaries.
            bits.read(1).unwrap();
        }
        for _ in 0..4 {
            // max_bytes_per_pic_denom, max_bits_per_mb_denom and both
            // log2_max_mv_length fields.
            bits.ue().unwrap();
        }
        (bits.ue().unwrap(), bits.ue().unwrap())
    }

    #[test]
    fn a_reordering_vui_is_rewritten_to_no_reordering() {
        let payload = sps_with_reordering(2, 4, 3);
        let rewritten = rewrite(&payload).unwrap().expect("a rewrite is needed");
        assert_eq!(read_restriction(&rewritten), (0, 3));
        // The rewrite is idempotent: a second pass has nothing left to change.
        assert_eq!(rewrite(&rewritten).unwrap(), None);
    }

    #[test]
    fn an_already_normalized_vui_is_left_alone() {
        let payload = sps_with_reordering(0, 3, 3);
        assert_eq!(rewrite(&payload).unwrap(), None);
    }

    #[test]
    fn a_missing_vui_is_synthesized_with_the_reference_count() {
        let payload = sps_without_vui(2);
        let rewritten = rewrite(&payload).unwrap().expect("a VUI is added");
        assert_eq!(read_restriction(&rewritten), (0, 2));
        assert_eq!(rewrite(&rewritten).unwrap(), None);
    }

    #[test]
    fn a_frame_without_an_sps_is_returned_unchanged() {
        // One non-IDR slice NAL unit, type 1.
        let frame = [0, 0, 0, 1, 0x41, 0x9a, 0x00];
        assert!(matches!(normalize(&frame).unwrap(), Cow::Borrowed(_)));
        assert!(matches!(
            normalize_nal(&[0x41, 0x9a]).unwrap(),
            Cow::Borrowed(_)
        ));
    }

    #[test]
    fn an_annex_b_frame_keeps_its_start_codes_and_other_nal_units() {
        let sps = sps_with_reordering(2, 4, 3);
        let mut frame = vec![0, 0, 0, 1, 0x67];
        frame.extend_from_slice(&sps);
        frame.extend_from_slice(&[0, 0, 1, 0x68, 0xee, 0x3c, 0x80]);
        let out = normalize(&frame).unwrap();
        assert!(matches!(out, Cow::Owned(_)));
        assert_eq!(&out[..5], &[0, 0, 0, 1, 0x67]);
        // The PPS that followed is byte-identical and still start-coded.
        assert!(out.windows(3).any(|w| w == [0, 0, 1]));
        assert_eq!(out[out.len() - 4..], [0x68, 0xee, 0x3c, 0x80]);
        // A second pass over the rewritten frame changes nothing.
        assert!(matches!(normalize(&out).unwrap(), Cow::Borrowed(_)));
    }

    #[test]
    fn a_bare_sps_nal_unit_is_rewritten_in_place() {
        let mut nal = vec![0x67];
        nal.extend_from_slice(&sps_with_reordering(2, 4, 3));
        let out = normalize_nal(&nal).unwrap();
        assert!(matches!(out, Cow::Owned(_)));
        assert_eq!(out[0], 0x67);
        assert_eq!(read_restriction(&out[1..]), (0, 3));
    }

    #[test]
    fn a_frame_that_does_not_start_with_a_start_code_is_rejected() {
        assert_eq!(normalize(&[0x67, 0x42]).unwrap_err(), SpsError::NalUnit);
        assert_eq!(normalize(&[]).unwrap_err(), SpsError::NalUnit);
    }

    #[test]
    fn a_nal_unit_with_the_forbidden_bit_or_an_unknown_type_is_rejected() {
        assert_eq!(normalize(&[0, 0, 1, 0xe7]).unwrap_err(), SpsError::NalUnit);
        assert_eq!(normalize(&[0, 0, 1, 0x7f]).unwrap_err(), SpsError::NalUnit);
        assert_eq!(normalize_nal(&[]).unwrap_err(), SpsError::NalUnit);
        assert_eq!(normalize_nal(&[0x80]).unwrap_err(), SpsError::NalUnit);
    }

    #[test]
    fn an_empty_or_oversized_sps_payload_is_rejected() {
        assert_eq!(rewrite(&[]).unwrap_err(), SpsError::SpsSize);
        assert_eq!(
            rewrite(&vec![0u8; MAX_SPS + 1]).unwrap_err(),
            SpsError::SpsSize
        );
    }

    #[test]
    fn a_truncated_or_unknown_profile_is_rejected() {
        // A profile the parser does not know, with nothing after it.
        assert_eq!(
            rewrite(&[0x01, 0x00, 0x00]).unwrap_err(),
            SpsError::Bitstream
        );
        // A known profile with the bitstream cut short.
        assert_eq!(
            rewrite(&[0x42, 0x00, 0x00, 0x80]).unwrap_err(),
            SpsError::Bitstream
        );
    }

    #[test]
    fn a_bad_emulation_prevention_byte_is_rejected() {
        // 00 00 03 followed by a byte above 3 is not a legal escape.
        assert_eq!(
            rewrite(&[0x42, 0x00, 0x00, 0x03, 0x09]).unwrap_err(),
            SpsError::Bitstream
        );
    }

    #[test]
    fn emulation_prevention_bytes_survive_the_rewrite() {
        // A payload whose rewritten form contains 00 00 00 must be re-escaped.
        let payload = sps_with_reordering(2, 4, 3);
        let rewritten = rewrite(&payload).unwrap().unwrap();
        let mut zeros = 0;
        for &byte in &rewritten {
            if zeros == 2 {
                assert_ne!(byte, 0, "a run of three zeros must be escaped");
            }
            zeros = if byte == 0 { zeros + 1 } else { 0 };
        }
    }

    #[test]
    fn a_frame_over_the_size_ceiling_is_rejected() {
        let frame = vec![0u8; MAX_FRAME + 1];
        assert_eq!(normalize(&frame).unwrap_err(), SpsError::FrameSize);
        assert_eq!(normalize_nal(&frame).unwrap_err(), SpsError::FrameSize);
    }
}
