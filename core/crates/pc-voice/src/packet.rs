//! Bounded, offline discovery and RTP framing; no socket or cryptography.
use std::net::IpAddr;

pub const DISCOVERY_SIZE: usize = 74;
/// Maximum UDP payload, including all RTP framing and any transport trailer.
pub const MAX_PACKET_SIZE: usize = 65_507;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PacketError {
    Size,
    Type,
    Length,
    Ssrc,
    Address,
    Port,
    Version,
    Extension,
    Padding,
}

pub fn discovery_request(ssrc: u32) -> [u8; DISCOVERY_SIZE] {
    let mut packet = [0; DISCOVERY_SIZE];
    packet[1] = 1;
    packet[3] = 70;
    packet[4..8].copy_from_slice(&ssrc.to_be_bytes());
    packet
}

/// Validated response suitable for a generation-fenced `Input::Discovered`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DiscoveryResponse {
    pub address: IpAddr,
    pub port: u16,
}
impl DiscoveryResponse {
    pub fn into_input(self, generation: u64, socket_epoch: u64) -> crate::Input {
        crate::Input::Discovered {
            generation,
            socket_epoch,
            address: self.address.to_string(),
            port: self.port,
        }
    }
}

pub fn discovery_response(
    packet: &[u8],
    expected_ssrc: u32,
) -> Result<DiscoveryResponse, PacketError> {
    if packet.len() != DISCOVERY_SIZE {
        return Err(PacketError::Size);
    }
    if u16::from_be_bytes([packet[0], packet[1]]) != 2 {
        return Err(PacketError::Type);
    }
    if u16::from_be_bytes([packet[2], packet[3]]) != 70 {
        return Err(PacketError::Length);
    }
    if u32::from_be_bytes(packet[4..8].try_into().unwrap()) != expected_ssrc {
        return Err(PacketError::Ssrc);
    }
    let address = &packet[8..72];
    let end = address
        .iter()
        .position(|&b| b == 0)
        .ok_or(PacketError::Address)?;
    let address = std::str::from_utf8(&address[..end])
        .map_err(|_| PacketError::Address)?
        .parse()
        .map_err(|_| PacketError::Address)?;
    let port = u16::from_be_bytes([packet[72], packet[73]]);
    if port == 0 {
        return Err(PacketError::Port);
    }
    Ok(DiscoveryResponse { address, port })
}

/// Inspects only the clear RTP-size header. Extension contents and padding may
/// be encrypted and must only be checked after successful authentication.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RtpHeader<'a> {
    pub associated_data: &'a [u8],
    pub remainder: &'a [u8],
    pub sequence: u16,
    pub timestamp: u32,
    pub ssrc: u32,
    pub payload_type: u8,
    pub marker: bool,
    pub has_extension: bool,
    pub has_padding: bool,
}
pub fn rtp_header(packet: &[u8]) -> Result<RtpHeader<'_>, PacketError> {
    if packet.len() < 12 || packet.len() > MAX_PACKET_SIZE {
        return Err(PacketError::Size);
    }
    if packet[0] >> 6 != 2 {
        return Err(PacketError::Version);
    }
    let has_extension = packet[0] & 0x10 != 0;
    let has_padding = packet[0] & 0x20 != 0;
    let csrc_end = 12usize
        .checked_add(
            usize::from(packet[0] & 0x0f)
                .checked_mul(4)
                .ok_or(PacketError::Size)?,
        )
        .ok_or(PacketError::Size)?;
    let header_end = csrc_end
        .checked_add(if has_extension { 4 } else { 0 })
        .ok_or(PacketError::Size)?;
    if header_end > packet.len() {
        return Err(PacketError::Size);
    }
    Ok(RtpHeader {
        associated_data: &packet[..header_end],
        remainder: &packet[header_end..],
        sequence: u16::from_be_bytes([packet[2], packet[3]]),
        timestamp: u32::from_be_bytes(packet[4..8].try_into().unwrap()),
        ssrc: u32::from_be_bytes(packet[8..12].try_into().unwrap()),
        payload_type: packet[1] & 0x7f,
        marker: packet[1] & 0x80 != 0,
        has_extension,
        has_padding,
    })
}

/// Parse a complete plaintext RTP packet, after authentication/decryption if applicable.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RtpPacket<'a> {
    pub header: RtpHeader<'a>,
    pub extension_data: &'a [u8],
    pub payload: &'a [u8],
    pub padding_len: usize,
}
pub fn parse_rtp(packet: &[u8]) -> Result<RtpPacket<'_>, PacketError> {
    let header = rtp_header(packet)?;
    let extension_len = if header.has_extension {
        let n = header.associated_data.len();
        usize::from(u16::from_be_bytes([packet[n - 2], packet[n - 1]]))
            .checked_mul(4)
            .ok_or(PacketError::Extension)?
    } else {
        0
    };
    if extension_len > header.remainder.len() {
        return Err(PacketError::Extension);
    }
    let padding_len = if header.has_padding {
        let n = usize::from(*packet.last().ok_or(PacketError::Padding)?);
        if n == 0 || n > header.remainder.len() - extension_len {
            return Err(PacketError::Padding);
        }
        n
    } else {
        0
    };
    Ok(RtpPacket {
        header,
        extension_data: &header.remainder[..extension_len],
        payload: &header.remainder[extension_len..header.remainder.len() - padding_len],
        padding_len,
    })
}

/// Encode the fixed 12-byte RTP voice header; payload and encryption are caller-owned.
pub fn encode_voice_header(sequence: u16, timestamp: u32, ssrc: u32) -> [u8; 12] {
    let mut out = [0; 12];
    out[0] = 0x80;
    out[1] = 0x78;
    out[2..4].copy_from_slice(&sequence.to_be_bytes());
    out[4..8].copy_from_slice(&timestamp.to_be_bytes());
    out[8..12].copy_from_slice(&ssrc.to_be_bytes());
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    fn response(ip: &str) -> [u8; 74] {
        let mut p = [0; 74];
        p[..8].copy_from_slice(&[0, 2, 0, 70, 1, 2, 3, 4]);
        p[8..8 + ip.len()].copy_from_slice(ip.as_bytes());
        p[72..].copy_from_slice(&[0x12, 0x34]);
        p
    }
    #[test]
    fn discovery_vectors_and_rejection() {
        let request = discovery_request(0x01020304);
        assert_eq!(&request[..8], &[0, 1, 0, 70, 1, 2, 3, 4]);
        assert!(request[8..].iter().all(|&b| b == 0));
        for ip in ["192.0.2.1", "2001:db8::1"] {
            let p = response(ip);
            let parsed = discovery_response(&p, 0x01020304).unwrap();
            assert_eq!(parsed.address.to_string(), ip);
            assert_eq!(parsed.port, 0x1234);
            for n in 0..74 {
                assert!(discovery_response(&p[..n], 0x01020304).is_err());
            }
            assert_eq!(discovery_response(&p, 0), Err(PacketError::Ssrc));
        }
        let mut p = response("192.0.2.1");
        p[1] = 1;
        assert_eq!(discovery_response(&p, 0x01020304), Err(PacketError::Type));
        p[1] = 2;
        p[3] = 69;
        assert_eq!(discovery_response(&p, 0x01020304), Err(PacketError::Length));
        p[3] = 70;
        p[8..72].fill(b'1');
        assert_eq!(
            discovery_response(&p, 0x01020304),
            Err(PacketError::Address)
        );
        p = response("192.0.2.1");
        p[72..].fill(0);
        assert_eq!(discovery_response(&p, 0x01020304), Err(PacketError::Port));
    }
    #[test]
    fn rtp_vectors_boundaries_and_padding() {
        assert_eq!(
            encode_voice_header(0x1234, 0x56789abc, 0xdef01234),
            [
                0x80, 0x78, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0, 0x12, 0x34
            ]
        );
        let p = [
            0xb1, 0xf8, 0x12, 0x34, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 0xbe, 0xde, 0, 1, 0xaa,
            0xbb, 0xcc, 0xdd, 0x55, 0, 2,
        ];
        let parsed = parse_rtp(&p).unwrap();
        assert_eq!(parsed.header.associated_data, &p[..20]);
        assert_eq!(parsed.extension_data, &[0xaa, 0xbb, 0xcc, 0xdd]);
        assert_eq!(parsed.payload, &[0x55]);
        assert_eq!(parsed.padding_len, 2);
        for n in 0..20 {
            assert!(rtp_header(&p[..n]).is_err());
        }
        for n in 20..24 {
            assert_eq!(parse_rtp(&p[..n]), Err(PacketError::Extension));
        }
        let mut bad = p;
        bad[0] = 0x71;
        assert_eq!(rtp_header(&bad), Err(PacketError::Version));
        bad = p;
        bad[18] = 0xff;
        bad[19] = 0xff;
        assert_eq!(parse_rtp(&bad), Err(PacketError::Extension));
        bad = p;
        bad[26] = 0;
        assert_eq!(parse_rtp(&bad), Err(PacketError::Padding));
        bad[26] = 4;
        assert_eq!(parse_rtp(&bad), Err(PacketError::Padding));
        assert_eq!(
            rtp_header(&vec![0; MAX_PACKET_SIZE + 1]),
            Err(PacketError::Size)
        );
    }
}
