use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};

use crate::{NetError, Result};

/// Parse a MAC address in `AA:BB:CC:DD:EE:FF`, `AA-BB-CC-DD-EE-FF`, or `AABBCCDDEEFF` format.
pub fn parse_mac_address(raw: &str) -> Result<[u8; 6]> {
    let hex_only: String = raw
        .trim()
        .chars()
        .filter(|c| *c != ':' && *c != '-' && *c != '.')
        .collect();
    if hex_only.len() != 12 {
        return Err(NetError::Resolution(format!(
            "invalid MAC address '{raw}': expected 12 hex digits"
        )));
    }
    let mut mac = [0u8; 6];
    for i in 0..6 {
        mac[i] = u8::from_str_radix(&hex_only[i * 2..i * 2 + 2], 16)
            .map_err(|_| NetError::Resolution(format!("invalid hex byte in MAC '{raw}'")))?;
    }
    Ok(mac)
}

/// Build an IEEE Wake-on-LAN Magic Packet (`0xFF * 6` followed by 16 repetitions of the 6-byte MAC).
pub fn build_magic_packet(mac: [u8; 6]) -> [u8; 102] {
    let mut pkt = [0u8; 102];
    pkt[0..6].fill(0xFF);
    for i in 0..16 {
        let off = 6 + i * 6;
        pkt[off..off + 6].copy_from_slice(&mac);
    }
    pkt
}

/// Broadcast a Wake-on-LAN Magic Packet across local IPv4 broadcast targets (ports 9 and 7).
pub fn send_local_wol(mac_str: &str, explicit_broadcast: Option<&str>) -> Result<[u8; 102]> {
    let mac = parse_mac_address(mac_str)?;
    let packet = build_magic_packet(mac);

    let sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0))?;
    sock.set_broadcast(true)?;

    let mut targets: Vec<SocketAddr> = Vec::new();
    if let Some(bcast) = explicit_broadcast.map(str::trim).filter(|s| !s.is_empty()) {
        if let Ok(addr) = bcast.parse::<SocketAddr>() {
            targets.push(addr);
        } else if let Ok(ip) = bcast.parse::<IpAddr>() {
            targets.push(SocketAddr::new(ip, 9));
            targets.push(SocketAddr::new(ip, 7));
        }
    }

    if targets.is_empty() {
        targets.push(SocketAddr::new(IpAddr::V4(Ipv4Addr::BROADCAST), 9));
        targets.push(SocketAddr::new(IpAddr::V4(Ipv4Addr::BROADCAST), 7));

        // Also send to subnet-directed broadcast addresses on all active IPv4 interfaces.
        if let Ok(ifaces) = if_addrs::get_if_addrs() {
            for iface in ifaces {
                if iface.is_loopback() {
                    continue;
                }
                if let if_addrs::IfAddr::V4(v4) = iface.addr {
                    if let Some(bcast_ip) = v4.broadcast {
                        let dst = SocketAddr::new(IpAddr::V4(bcast_ip), 9);
                        if !targets.contains(&dst) {
                            targets.push(dst);
                        }
                    }
                }
            }
        }
    }

    let mut sent_any = false;
    let mut last_err = None;
    for dst in targets {
        match sock.send_to(&packet, dst) {
            Ok(_) => sent_any = true,
            Err(e) => last_err = Some(e),
        }
    }
    if !sent_any {
        if let Some(e) = last_err {
            return Err(NetError::Io(e));
        }
    }
    Ok(packet)
}
