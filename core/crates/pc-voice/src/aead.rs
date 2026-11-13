//! RTP-size transport encryption, separate from DAVE frame encryption.
use crate::{
    Mode, TransportKey,
    packet::{self, MAX_PACKET_SIZE, PacketError},
};
use aes_gcm::{
    Aes256Gcm,
    aead::{AeadInPlace, KeyInit},
};
use chacha20poly1305::XChaCha20Poly1305;
const TRAILER: usize = 20;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Packet(PacketError),
    Size,
    Authentication,
    Exhausted,
    Replay,
}
impl From<PacketError> for Error {
    fn from(value: PacketError) -> Self {
        Self::Packet(value)
    }
}
/// Upstream clients use different suffix byte orders. The driver must choose
/// the sender convention explicitly; authenticated nonce bytes remain opaque to AEAD.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CounterEncoding {
    LittleEndian,
    BigEndian,
}
impl CounterEncoding {
    fn encode(self, value: u32) -> [u8; 4] {
        match self {
            Self::LittleEndian => value.to_le_bytes(),
            Self::BigEndian => value.to_be_bytes(),
        }
    }
    fn decode(self, value: [u8; 4]) -> u32 {
        match self {
            Self::LittleEndian => u32::from_le_bytes(value),
            Self::BigEndian => u32::from_be_bytes(value),
        }
    }
}
enum Cipher {
    Aes(Box<Aes256Gcm>),
    XChaCha(XChaCha20Poly1305),
}
impl Cipher {
    fn new(mode: Mode, key: TransportKey) -> Self {
        match mode {
            Mode::Aes256GcmRtpSize => Self::Aes(Box::new(Aes256Gcm::new((&key.0).into()))),
            Mode::XChaCha20Poly1305RtpSize => {
                Self::XChaCha(XChaCha20Poly1305::new((&key.0).into()))
            }
        }
    }
    fn seal(&self, suffix: [u8; 4], aad: &[u8], body: &mut Vec<u8>) -> Result<(), Error> {
        let mut nonce = [0u8; 24];
        nonce[..4].copy_from_slice(&suffix);
        match self {
            Self::Aes(c) => c.encrypt_in_place((&nonce[..12]).into(), aad, body),
            Self::XChaCha(c) => c.encrypt_in_place((&nonce).into(), aad, body),
        }
        .map_err(|_| Error::Authentication)
    }
    fn open(&self, suffix: [u8; 4], aad: &[u8], body: &mut Vec<u8>) -> Result<(), Error> {
        let mut nonce = [0u8; 24];
        nonce[..4].copy_from_slice(&suffix);
        match self {
            Self::Aes(c) => c.decrypt_in_place((&nonce[..12]).into(), aad, body),
            Self::XChaCha(c) => c.decrypt_in_place((&nonce).into(), aad, body),
        }
        .map_err(|_| Error::Authentication)
    }
}
/// Own exactly one sender for each fresh negotiated key; never recreate it for the same key.
pub struct Sender {
    cipher: Cipher,
    next: Option<u32>,
    encoding: CounterEncoding,
}
impl Sender {
    pub fn new(mode: Mode, key: TransportKey, encoding: CounterEncoding) -> Self {
        Self {
            cipher: Cipher::new(mode, key),
            next: Some(0),
            encoding,
        }
    }
    /// Encrypt a complete plaintext RTP packet; each attempted encryption consumes a nonce.
    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, Error> {
        if plaintext
            .len()
            .checked_add(TRAILER)
            .is_none_or(|n| n > MAX_PACKET_SIZE)
        {
            return Err(Error::Size);
        }
        packet::parse_rtp(plaintext)?;
        let header = packet::rtp_header(plaintext)?;
        let counter = self.next.ok_or(Error::Exhausted)?;
        self.next = counter.checked_add(1);
        let suffix = self.encoding.encode(counter);
        let mut body = header.remainder.to_vec();
        self.cipher
            .seal(suffix, header.associated_data, &mut body)?;
        let mut out = Vec::with_capacity(plaintext.len() + TRAILER);
        out.extend_from_slice(header.associated_data);
        out.extend_from_slice(&body);
        out.extend_from_slice(&suffix);
        Ok(out)
    }
}
/// Receiver for one sender/SSRC and key, with a bounded 64-packet replay window.
pub struct Receiver {
    cipher: Cipher,
    highest: Option<u32>,
    seen: u64,
    encoding: CounterEncoding,
}
impl Receiver {
    pub fn new(mode: Mode, key: TransportKey, encoding: CounterEncoding) -> Self {
        Self {
            cipher: Cipher::new(mode, key),
            highest: None,
            seen: 0,
            encoding,
        }
    }
    pub fn decrypt(&mut self, encrypted: &[u8]) -> Result<Vec<u8>, Error> {
        let header = packet::rtp_header(encrypted)?;
        if header.remainder.len() < TRAILER {
            return Err(Error::Size);
        }
        let body_end = encrypted.len() - 4;
        let suffix: [u8; 4] = encrypted[body_end..].try_into().map_err(|_| Error::Size)?;
        let counter = self.encoding.decode(suffix);
        let mut body = encrypted[header.associated_data.len()..body_end].to_vec();
        self.cipher
            .open(suffix, header.associated_data, &mut body)?;
        let mut out = Vec::with_capacity(header.associated_data.len() + body.len());
        out.extend_from_slice(header.associated_data);
        out.extend_from_slice(&body);
        packet::parse_rtp(&out)?;
        match self.highest {
            None => {
                self.highest = Some(counter);
                self.seen = 1;
            }
            Some(high) if counter > high => {
                let shift = counter - high;
                self.seen = if shift >= 64 {
                    1
                } else {
                    (self.seen << shift) | 1
                };
                self.highest = Some(counter);
            }
            Some(high) => {
                let delta = high - counter;
                if delta >= 64 || self.seen & (1u64 << delta) != 0 {
                    return Err(Error::Replay);
                }
                self.seen |= 1u64 << delta;
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn key() -> TransportKey {
        TransportKey([0; 32])
    }
    fn modes() -> [Mode; 2] {
        [Mode::Aes256GcmRtpSize, Mode::XChaCha20Poly1305RtpSize]
    }
    fn packet() -> Vec<u8> {
        vec![
            0xb0, 0x78, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0xbe, 0xde, 0, 1, 1, 2, 3, 4, 0x55, 0, 2,
        ]
    }
    #[test]
    fn published_vectors() {
        // NIST GCM test case: AES-256, zero key and 96-bit zero IV, empty input.
        let c = Aes256Gcm::new((&[0u8; 32]).into());
        let mut b = Vec::new();
        c.encrypt_in_place((&[0u8; 12]).into(), b"", &mut b)
            .unwrap();
        assert_eq!(
            b,
            [
                0x53, 0x0f, 0x8a, 0xfb, 0xc7, 0x45, 0x36, 0xb9, 0xa9, 0x63, 0xb4, 0xf1, 0xc4, 0xcb,
                0x73, 0x8b
            ]
        );
        // IETF XChaCha draft appendix A.3.1; compare its published tag.
        let key: Vec<u8> = (0x80..=0x9f).collect();
        let nonce: Vec<u8> = (0x40..=0x57).collect();
        let aad = [
            0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7,
        ];
        let mut body = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".to_vec();
        XChaCha20Poly1305::new(key.as_slice().into())
            .encrypt_in_place(nonce.as_slice().into(), &aad, &mut body)
            .unwrap();
        assert_eq!(
            &body[body.len() - 16..],
            &[
                0xc0, 0x87, 0x59, 0x24, 0xc1, 0xc7, 0x98, 0x79, 0x47, 0xde, 0xaf, 0xd8, 0x78, 0x0a,
                0xcf, 0x49
            ]
        );
    }
    #[test]
    fn packets_authentication_and_replay() {
        for mode in modes() {
            let mut s = Sender::new(mode, key(), CounterEncoding::LittleEndian);
            let mut r = Receiver::new(mode, key(), CounterEncoding::LittleEndian);
            let plain = packet();
            let first = s.encrypt(&plain).unwrap();
            let second = s.encrypt(&plain).unwrap();
            let expected: &[u8] = match mode {
                Mode::Aes256GcmRtpSize => &[
                    0xb0, 0x78, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0xbe, 0xde, 0, 1, 0xcf, 0xa5, 0x43,
                    0x39, 0x18, 0x60, 0x69, 0x09, 0x4c, 0xc8, 0xc7, 0x96, 0xb4, 0xba, 0xe5, 0x72,
                    0xcb, 0x2c, 0xbf, 0x60, 0xda, 0xa6, 0x45, 0, 0, 0, 0,
                ],
                Mode::XChaCha20Poly1305RtpSize => &[
                    0xb0, 0x78, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0xbe, 0xde, 0, 1, 0x79, 0x9c, 0x95,
                    0x8d, 0xb0, 0x20, 0x8f, 0xa8, 0x0f, 0x3f, 0x4c, 0x98, 0x5e, 0xbe, 0xf6, 0x05,
                    0x6d, 0x8f, 0x75, 0xa2, 0x5f, 0xb3, 0x89, 0, 0, 0, 0,
                ],
            };
            assert_eq!(first, expected);
            assert_eq!(&first[first.len() - 4..], &[0, 0, 0, 0]);
            assert_eq!(&second[second.len() - 4..], &[1, 0, 0, 0]);
            for i in [2, 16, 20, first.len() - 5, first.len() - 1] {
                let mut bad = first.clone();
                bad[i] ^= 1;
                assert_eq!(r.decrypt(&bad), Err(Error::Authentication));
            }
            for n in 0..first.len() {
                assert!(r.decrypt(&first[..n]).is_err());
            }
            assert_eq!(r.decrypt(&second).unwrap(), plain);
            assert_eq!(r.decrypt(&first).unwrap(), plain);
            assert_eq!(r.decrypt(&first), Err(Error::Replay));
            let mut invalid = packet();
            *invalid.last_mut().unwrap() = 0;
            assert!(s.encrypt(&invalid).is_err());
            let third = s.encrypt(&plain).unwrap();
            assert_eq!(&third[third.len() - 4..], &[2, 0, 0, 0]);
            assert!(s.encrypt(&vec![0; MAX_PACKET_SIZE]).is_err());
            s.next = Some(u32::MAX);
            let last = s.encrypt(&plain).unwrap();
            assert_eq!(&last[last.len() - 4..], &[255; 4]);
            assert_eq!(s.encrypt(&plain), Err(Error::Exhausted));
        }
    }
    #[test]
    fn replay_window_boundary_and_invalid_plaintext_do_not_poison_state() {
        for mode in modes() {
            let plain = packet();
            let mut sender = Sender::new(mode, key(), CounterEncoding::LittleEndian);
            let mut receiver = Receiver::new(mode, key(), CounterEncoding::LittleEndian);
            let frames: Vec<_> = (0..=65).map(|_| sender.encrypt(&plain).unwrap()).collect();
            // A valid tag does not make malformed plaintext a valid RTP packet.
            let mut bad_plain = plain.clone();
            *bad_plain.last_mut().unwrap() = 0;
            let header = packet::rtp_header(&bad_plain).unwrap();
            let suffix = 1000_u32.to_le_bytes();
            let mut body = header.remainder.to_vec();
            sender
                .cipher
                .seal(suffix, header.associated_data, &mut body)
                .unwrap();
            let mut forged = header.associated_data.to_vec();
            forged.extend(body);
            forged.extend(suffix);
            assert_eq!(
                receiver.decrypt(&forged),
                Err(Error::Packet(PacketError::Padding))
            );
            // Invalid authenticated plaintext must not advance the replay window to 1000.
            assert_eq!(receiver.decrypt(&frames[0]).unwrap(), plain);
            assert_eq!(receiver.decrypt(&frames[65]).unwrap(), plain);
            assert_eq!(receiver.decrypt(&frames[1]), Err(Error::Replay));
            assert_eq!(receiver.decrypt(&frames[2]).unwrap(), plain); // 63 behind remains valid.
            assert_eq!(receiver.decrypt(&frames[2]), Err(Error::Replay));
            assert_eq!(receiver.decrypt(&frames[0]), Err(Error::Replay));
        }
    }
    #[test]
    fn explicit_counter_conventions_survive_byte_boundary() {
        for mode in modes() {
            for encoding in [CounterEncoding::LittleEndian, CounterEncoding::BigEndian] {
                let mut sender = Sender::new(mode, key(), encoding);
                let mut receiver = Receiver::new(mode, key(), encoding);
                let plain = packet();
                for counter in 0..=256 {
                    let encrypted = sender.encrypt(&plain).unwrap();
                    assert_eq!(&encrypted[encrypted.len() - 4..], &encoding.encode(counter));
                    assert_eq!(receiver.decrypt(&encrypted).unwrap(), plain);
                }
            }
        }
    }
}
