use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket};

use socket2::{Domain, Protocol, Socket, Type};
use vx_state::ConnectionState;

use crate::mux_socket::is_relay_virtual_addr;
use crate::Result;

/// 8 MiB OS UDP socket buffer target for 4K@120Hz / 2K@170Hz burst resilience.
pub const TARGET_SOCKET_BUF_BYTES: usize = 8 * 1024 * 1024;

const BUFFER_STEPS: [usize; 5] = [
    TARGET_SOCKET_BUF_BYTES,
    4 * 1024 * 1024,
    2 * 1024 * 1024,
    1024 * 1024,
    512 * 1024,
];

/// Bind a dual-stack `[::]` UDP socket (falling back cleanly to IPv4 if IPv6 is unavailable)
/// with 8 MiB send/recv OS socket buffers (stepping down gracefully to OS `maxsockbuf` limits).
pub fn bind_dual_stack_udp(bind_addr: SocketAddr, target_buf_bytes: usize) -> Result<UdpSocket> {
    let sock = match bind_addr {
        SocketAddr::V6(v6) => match create_v6_socket(v6, true) {
            Ok(s) => s,
            Err(e) => {
                tracing::debug!("dual-stack IPv6 bind failed ({e}), falling back to IPv4");
                create_v4_socket(SocketAddr::new(
                    IpAddr::V4(Ipv4Addr::UNSPECIFIED),
                    bind_addr.port(),
                ))?
            }
        },
        SocketAddr::V4(_) => create_v4_socket(bind_addr)?,
    };

    configure_socket_buffers(&sock, target_buf_bytes);
    sock.set_nonblocking(true)?;
    Ok(sock.into())
}

fn create_v6_socket(v6: std::net::SocketAddrV6, dual_stack: bool) -> std::io::Result<Socket> {
    let sock = Socket::new(Domain::IPV6, Type::DGRAM, Some(Protocol::UDP))?;
    // Do NOT set SO_REUSEADDR on UDP host sockets: on Windows it allows two processes
    // (e.g. background service + UI) to bind the same port simultaneously and silently hijack packets.
    if dual_stack && v6.ip().is_unspecified() {
        let _ = sock.set_only_v6(false);
    }
    sock.bind(&SocketAddr::V6(v6).into())?;
    Ok(sock)
}

fn create_v4_socket(v4: SocketAddr) -> std::io::Result<Socket> {
    let sock = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    sock.bind(&v4.into())?;
    Ok(sock)
}

fn configure_socket_buffers(sock: &Socket, target_bytes: usize) {
    let mut snd_ok = false;
    let mut rcv_ok = false;
    for &step in &BUFFER_STEPS {
        let req = step.min(target_bytes);
        if !snd_ok && sock.set_send_buffer_size(req).is_ok() {
            snd_ok = true;
        }
        if !rcv_ok && sock.set_recv_buffer_size(req).is_ok() {
            rcv_ok = true;
        }
        if snd_ok && rcv_ok {
            break;
        }
    }
    tracing::debug!(
        send_buf = ?sock.send_buffer_size(),
        recv_buf = ?sock.recv_buffer_size(),
        "configured UDP socket buffers"
    );
}

/// Classify a connected peer IP into Relay, LAN, direct global IPv6, or P2P IPv4.
pub fn classify_peer_addr(addr: SocketAddr) -> ConnectionState {
    if is_relay_virtual_addr(addr) {
        return ConnectionState::ConnectedRelay;
    }
    match addr.ip() {
        IpAddr::V4(v4) => {
            if v4.is_loopback() || v4.is_private() || v4.is_link_local() {
                ConnectionState::ConnectedLan
            } else {
                ConnectionState::ConnectedP2p
            }
        }
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return classify_peer_addr(SocketAddr::new(IpAddr::V4(mapped), addr.port()));
            }
            if v6.is_loopback() || is_v6_local(v6) {
                ConnectionState::ConnectedLan
            } else {
                ConnectionState::ConnectedIpv6
            }
        }
    }
}

fn is_v6_local(ip: Ipv6Addr) -> bool {
    let seg0 = ip.segments()[0];
    // Unique local (fc00::/7) or link-local (fe80::/10)
    (seg0 & 0xfe00) == 0xfc00 || (seg0 & 0xffc0) == 0xfe80
}

fn is_rfc2544_benchmark_or_fake_ip(v4: Ipv4Addr) -> bool {
    let o = v4.octets();
    // 198.18.0.0/15 (RFC 2544 benchmarking; widely used by Clash/Mihomo TUN fake-IP
    // and internally reserved by Velox RelayMuxSocket virtual relay addresses).
    o[0] == 198 && (o[1] == 18 || o[1] == 19)
}

fn is_clash_fake_ipv6(v6: Ipv6Addr) -> bool {
    let s = v6.segments();
    // Common Clash/Mihomo TUN virtual IPv6 ULA prefix (fdfe:dcba:9876::/48).
    s[0] == 0xfdfe && s[1] == 0xdcba && s[2] == 0x9876
}

/// Returns true if `ip` is a routable LAN/WAN address suitable for mDNS advertisement
/// and remote QUIC dialing (excluding loopback, link-local, unspecified, multicast,
/// and TUN fake-IP ranges such as 198.18.0.0/15).
pub fn is_dialable_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            !v4.is_loopback()
                && !v4.is_unspecified()
                && !v4.is_link_local()
                && !v4.is_broadcast()
                && !v4.is_multicast()
                && !is_rfc2544_benchmark_or_fake_ip(v4)
        }
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return is_dialable_ip(IpAddr::V4(mapped));
            }
            let seg0 = v6.segments()[0];
            let is_link_local = (seg0 & 0xffc0) == 0xfe80;
            !v6.is_loopback()
                && !v6.is_unspecified()
                && !v6.is_multicast()
                && !is_link_local
                && !is_clash_fake_ipv6(v6)
        }
    }
}

/// Sort priority for remote dialing candidates (lower = preferred):
/// 0 = RFC 1918 private LAN IPv4 (192.168/16, 10/8, 172.16/12)
/// 1 = Other dialable IPv4 (e.g. public IPv4 or Tailscale/CGNAT 100.64/10)
/// 2 = Global unicast IPv6 (2000::/3)
/// 3 = Other dialable IPv6 (e.g. ULA fc00::/7)
pub fn ip_dial_priority(ip: IpAddr) -> u8 {
    match ip {
        IpAddr::V4(v4) => {
            if v4.is_private() {
                0
            } else {
                1
            }
        }
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return ip_dial_priority(IpAddr::V4(mapped));
            }
            let seg0 = v6.segments()[0];
            if (seg0 & 0xe000) == 0x2000 {
                2
            } else {
                3
            }
        }
    }
}

/// Enumerate dialable local IPv4 and IPv6 addresses for mDNS / relay directory registration.
pub fn enumerate_local_ips() -> Vec<IpAddr> {
    let mut out = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if iface.is_loopback() {
                continue;
            }
            let ip = iface.ip();
            if !is_dialable_ip(ip) {
                continue;
            }
            if !out.contains(&ip) {
                out.push(ip);
            }
        }
    }
    out.sort_by(|a, b| {
        ip_dial_priority(*a)
            .cmp(&ip_dial_priority(*b))
            .then_with(|| a.to_string().cmp(&b.to_string()))
    });
    out
}
