use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::time::Duration;

use rand::RngCore;
use tokio::net::UdpSocket;

use crate::{NetError, Result};

/// RFC 5389 STUN fixed magic cookie (`0x2112A442`).
pub const STUN_MAGIC_COOKIE: u32 = 0x2112_A442;
const STUN_BINDING_REQUEST: u16 = 0x0001;
const STUN_BINDING_SUCCESS: u16 = 0x0101;
const ATTR_MAPPED_ADDRESS: u16 = 0x0001;
const ATTR_XOR_MAPPED_ADDRESS: u16 = 0x0020;

/// Build a valid 20-byte RFC 5389 STUN Binding Request.
pub fn build_binding_request(tx_id: [u8; 12]) -> [u8; 20] {
    let mut buf = [0u8; 20];
    buf[0..2].copy_from_slice(&STUN_BINDING_REQUEST.to_be_bytes());
    buf[2..4].copy_from_slice(&0u16.to_be_bytes()); // message length = 0
    buf[4..8].copy_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
    buf[8..20].copy_from_slice(&tx_id);
    buf
}

/// Parse an incoming RFC 5389 STUN Binding Request, returning its 96-bit transaction ID if valid.
pub fn parse_binding_request(buf: &[u8]) -> Option<[u8; 12]> {
    if buf.len() < 20 {
        return None;
    }
    let msg_type = u16::from_be_bytes([buf[0], buf[1]]);
    let cookie = u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]]);
    if msg_type != STUN_BINDING_REQUEST || cookie != STUN_MAGIC_COOKIE {
        return None;
    }
    let mut tx_id = [0u8; 12];
    tx_id.copy_from_slice(&buf[8..20]);
    Some(tx_id)
}

/// Build an RFC 5389 STUN Binding Success Response encoding `XOR-MAPPED-ADDRESS` (IPv4 & IPv6).
pub fn build_binding_success_response(tx_id: [u8; 12], peer: SocketAddr) -> Vec<u8> {
    let cookie_bytes = STUN_MAGIC_COOKIE.to_be_bytes();
    let xport = peer.port() ^ ((STUN_MAGIC_COOKIE >> 16) as u16);

    let mut attr_val = Vec::with_capacity(20);
    attr_val.push(0x00); // reserved
    match peer.ip() {
        IpAddr::V4(v4) => {
            attr_val.push(0x01); // IPv4 family
            attr_val.extend_from_slice(&xport.to_be_bytes());
            let octets = v4.octets();
            for i in 0..4 {
                attr_val.push(octets[i] ^ cookie_bytes[i]);
            }
        }
        IpAddr::V6(v6) => {
            attr_val.push(0x02); // IPv6 family
            attr_val.extend_from_slice(&xport.to_be_bytes());
            let mut mask = [0u8; 16];
            mask[0..4].copy_from_slice(&cookie_bytes);
            mask[4..16].copy_from_slice(&tx_id);
            let octets = v6.octets();
            for i in 0..16 {
                attr_val.push(octets[i] ^ mask[i]);
            }
        }
    }

    let attr_total_len = 4 + attr_val.len();
    let mut out = Vec::with_capacity(20 + attr_total_len);
    out.extend_from_slice(&STUN_BINDING_SUCCESS.to_be_bytes());
    out.extend_from_slice(&(attr_total_len as u16).to_be_bytes());
    out.extend_from_slice(&cookie_bytes);
    out.extend_from_slice(&tx_id);
    out.extend_from_slice(&ATTR_XOR_MAPPED_ADDRESS.to_be_bytes());
    out.extend_from_slice(&(attr_val.len() as u16).to_be_bytes());
    out.extend_from_slice(&attr_val);
    out
}

/// Parse an RFC 5389 STUN Binding Success Response, extracting `XOR-MAPPED-ADDRESS` (or `MAPPED-ADDRESS`).
pub fn parse_binding_response(buf: &[u8], expected_tx_id: &[u8; 12]) -> Result<SocketAddr> {
    if buf.len() < 20 {
        return Err(NetError::Stun("STUN response shorter than 20 bytes".into()));
    }
    let msg_type = u16::from_be_bytes([buf[0], buf[1]]);
    let msg_len = u16::from_be_bytes([buf[2], buf[3]]) as usize;
    let cookie = u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]]);
    if msg_type != STUN_BINDING_SUCCESS {
        return Err(NetError::Stun(format!(
            "unexpected STUN message type 0x{msg_type:04x}"
        )));
    }
    if cookie != STUN_MAGIC_COOKIE {
        return Err(NetError::Stun("STUN magic cookie mismatch".into()));
    }
    if &buf[8..20] != expected_tx_id {
        return Err(NetError::Stun("STUN transaction ID mismatch".into()));
    }
    if buf.len() < 20 + msg_len {
        return Err(NetError::Stun("truncated STUN attribute body".into()));
    }

    let mut offset = 20usize;
    let end = 20 + msg_len;
    let mut fallback_mapped: Option<SocketAddr> = None;

    while offset + 4 <= end {
        let attr_type = u16::from_be_bytes([buf[offset], buf[offset + 1]]);
        let attr_len = u16::from_be_bytes([buf[offset + 2], buf[offset + 3]]) as usize;
        offset += 4;
        if offset + attr_len > end {
            break;
        }
        let val = &buf[offset..offset + attr_len];
        if attr_type == ATTR_XOR_MAPPED_ADDRESS {
            if let Some(addr) = decode_mapped_attr(val, true, expected_tx_id) {
                return Ok(addr);
            }
        } else if attr_type == ATTR_MAPPED_ADDRESS && fallback_mapped.is_none() {
            fallback_mapped = decode_mapped_attr(val, false, expected_tx_id);
        }
        // STUN attributes are padded to 4-byte boundaries.
        let padded = (attr_len + 3) & !3;
        offset += padded;
    }

    fallback_mapped.ok_or_else(|| {
        NetError::Stun("no XOR-MAPPED-ADDRESS or MAPPED-ADDRESS attribute found".into())
    })
}

fn decode_mapped_attr(val: &[u8], xor: bool, tx_id: &[u8; 12]) -> Option<SocketAddr> {
    if val.len() < 8 {
        return None;
    }
    let family = val[1];
    let raw_port = u16::from_be_bytes([val[2], val[3]]);
    let port = if xor {
        raw_port ^ ((STUN_MAGIC_COOKIE >> 16) as u16)
    } else {
        raw_port
    };
    let cookie_bytes = STUN_MAGIC_COOKIE.to_be_bytes();

    match family {
        0x01 if val.len() >= 8 => {
            let mut octets = [val[4], val[5], val[6], val[7]];
            if xor {
                for i in 0..4 {
                    octets[i] ^= cookie_bytes[i];
                }
            }
            Some(SocketAddr::new(IpAddr::V4(Ipv4Addr::from(octets)), port))
        }
        0x02 if val.len() >= 20 => {
            let mut octets = [0u8; 16];
            octets.copy_from_slice(&val[4..20]);
            if xor {
                let mut mask = [0u8; 16];
                mask[0..4].copy_from_slice(&cookie_bytes);
                mask[4..16].copy_from_slice(tx_id);
                for i in 0..16 {
                    octets[i] ^= mask[i];
                }
            }
            Some(SocketAddr::new(IpAddr::V6(Ipv6Addr::from(octets)), port))
        }
        _ => None,
    }
}

/// Discover this host's external NAT reflexive `SocketAddr` by querying an RFC 5389 STUN server.
pub async fn discover_external_endpoint(
    stun_server: SocketAddr,
    timeout: Duration,
) -> Result<SocketAddr> {
    let bind_addr = match stun_server {
        SocketAddr::V4(_) => SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0),
        SocketAddr::V6(_) => SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0),
    };
    let sock = UdpSocket::bind(bind_addr).await?;
    discover_external_endpoint_on(&sock, stun_server, timeout).await
}

/// Perform an RFC 5389 STUN Binding query over an existing UDP socket.
pub async fn discover_external_endpoint_on(
    sock: &UdpSocket,
    stun_server: SocketAddr,
    timeout: Duration,
) -> Result<SocketAddr> {
    let mut tx_id = [0u8; 12];
    rand::rngs::OsRng.fill_bytes(&mut tx_id);
    let req = build_binding_request(tx_id);

    let mut recv_buf = [0u8; 512];
    let per_try = (timeout / 2).max(Duration::from_millis(150));

    for _attempt in 0..2 {
        sock.send_to(&req, stun_server).await?;
        let recv_fut = async {
            loop {
                let (n, _from) = sock.recv_from(&mut recv_buf).await?;
                if let Ok(mapped) = parse_binding_response(&recv_buf[..n], &tx_id) {
                    return Ok::<SocketAddr, NetError>(mapped);
                }
            }
        };
        if let Ok(res) = tokio::time::timeout(per_try, recv_fut).await {
            return res;
        }
    }

    Err(NetError::Stun(format!(
        "STUN binding request to {stun_server} timed out"
    )))
}
