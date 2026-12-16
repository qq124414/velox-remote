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
    let _ = sock.set_reuse_address(true);
    if dual_stack && v6.ip().is_unspecified() {
        let _ = sock.set_only_v6(false);
    }
    sock.bind(&SocketAddr::V6(v6).into())?;
    Ok(sock)
}

fn create_v4_socket(v4: SocketAddr) -> std::io::Result<Socket> {
    let sock = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    let _ = sock.set_reuse_address(true);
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

/// Enumerate non-loopback local IPv4 and IPv6 addresses for mDNS / relay directory registration.
pub fn enumerate_local_ips() -> Vec<IpAddr> {
    let mut out = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if iface.is_loopback() {
                continue;
            }
            let ip = iface.ip();
            if let IpAddr::V6(v6) = ip {
                // Skip link-local IPv6 without zone scope for remote dialing.
                if (v6.segments()[0] & 0xffc0) == 0xfe80 {
                    continue;
                }
            }
            if !out.contains(&ip) {
                out.push(ip);
            }
        }
    }
    out.sort_by_key(|ip| ip.is_ipv6());
    out
}
