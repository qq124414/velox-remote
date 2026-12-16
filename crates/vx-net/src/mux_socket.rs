use std::collections::HashMap;
use std::fmt;
use std::io::{self, IoSliceMut};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use parking_lot::{Mutex, RwLock};
use quinn::udp::{RecvMeta, Transmit};
use quinn::{AsyncUdpSocket, UdpPoller};
use rand::RngCore;
use tokio::io::ReadBuf;
use tokio::net::UdpSocket;
use tokio::sync::oneshot;
use vx_protocol::{DatagramKind, RelayDatagramHeader};

use crate::stun::{build_binding_request, parse_binding_response, STUN_MAGIC_COOKIE};
use crate::{NetError, Result};

/// Virtual IPv4 prefix (`198.18.0.0/16`, RFC 2544 benchmarking block) used internally by
/// `RelayMuxSocket` to represent relay-tunneled QUIC peers so `quinn` routes them cleanly through
/// `vx-relay` while distinguishing `ConnectionState::ConnectedRelay`.
pub fn is_relay_virtual_addr(addr: SocketAddr) -> bool {
    match addr.ip() {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            o[0] == 198 && o[1] == 18
        }
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                let o = mapped.octets();
                o[0] == 198 && o[1] == 18
            } else {
                false
            }
        }
    }
}

fn virtual_addr_for_token(token: u64, ipv6_socket: bool) -> SocketAddr {
    let b2 = ((token >> 24) & 0xFF) as u8;
    let b3 = (((token >> 16) & 0xFF) as u8).max(1);
    let port = 10_000u16.wrapping_add((token & 0x7FFF) as u16);
    let v4 = Ipv4Addr::new(198, 18, b2, b3);
    if ipv6_socket {
        SocketAddr::new(IpAddr::V6(v4.to_ipv6_mapped()), port)
    } else {
        SocketAddr::new(IpAddr::V4(v4), port)
    }
}

/// Normalize a destination `SocketAddr` to match the local socket's IPv4/IPv6 dual-stack family.
fn normalize_dest_for_socket(dest: SocketAddr, local_is_v6: bool) -> SocketAddr {
    match (dest, local_is_v6) {
        (SocketAddr::V4(v4), true) => {
            SocketAddr::new(IpAddr::V6(v4.ip().to_ipv6_mapped()), v4.port())
        }
        (SocketAddr::V6(v6), false) => {
            if let Some(mapped) = v6.ip().to_ipv4_mapped() {
                SocketAddr::new(IpAddr::V4(mapped), v6.port())
            } else {
                dest
            }
        }
        _ => dest,
    }
}

/// Custom `quinn::AsyncUdpSocket` multiplexer sharing ONE OS UDP socket for:
/// 1. Direct QUIC traffic (LAN / IPv6 / P2P hole-punched IPv4)
/// 2. Live RFC 5389 STUN external reflexive port discovery on the exact media socket
/// 3. Coordinated simultaneous UDP hole-punch probes (`RelayDatagramHeader::FLAG_PUNCH`)
/// 4. Transparent QUIC-over-Relay tunneling (`RelayDatagramHeader::FLAG_DATA`) via `vx-relay`
pub struct RelayMuxSocket {
    inner: RwLock<Option<Arc<UdpSocket>>>,
    local_addr: SocketAddr,
    stun_waiters: Mutex<HashMap<[u8; 12], oneshot::Sender<SocketAddr>>>,
    relay_by_vaddr: RwLock<HashMap<SocketAddr, (SocketAddr, u64)>>,
    vaddr_by_token: RwLock<HashMap<u64, SocketAddr>>,
}

impl fmt::Debug for RelayMuxSocket {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RelayMuxSocket")
            .field("local_addr", &self.local_addr)
            .finish()
    }
}

impl RelayMuxSocket {
    pub fn from_std(std_sock: std::net::UdpSocket) -> io::Result<Arc<Self>> {
        std_sock.set_nonblocking(true)?;
        let local_addr = std_sock.local_addr()?;
        let inner = UdpSocket::from_std(std_sock)?;
        Ok(Arc::new(Self {
            inner: RwLock::new(Some(Arc::new(inner))),
            local_addr,
            stun_waiters: Mutex::new(HashMap::new()),
            relay_by_vaddr: RwLock::new(HashMap::new()),
            vaddr_by_token: RwLock::new(HashMap::new()),
        }))
    }

    pub fn local_addr_cached(&self) -> SocketAddr {
        self.local_addr
    }

    fn socket(&self) -> io::Result<Arc<UdpSocket>> {
        self.inner
            .read()
            .as_ref()
            .cloned()
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotConnected, "relay mux socket closed"))
    }

    /// Immediately drop the underlying OS UDP socket so its local port can be rebound with 0ms delay.
    pub fn close_socket(&self) {
        let _ = self.inner.write().take();
        self.stun_waiters.lock().clear();
    }

    /// Register a relay route mapping a virtual QUIC peer `SocketAddr` <-> `(relay_udp, token)`.
    pub fn register_relay_route(&self, relay_udp: SocketAddr, token: u64) -> SocketAddr {
        let norm_relay = normalize_dest_for_socket(relay_udp, self.local_addr.is_ipv6());
        let vaddr = virtual_addr_for_token(token, self.local_addr.is_ipv6());
        self.relay_by_vaddr
            .write()
            .insert(vaddr, (norm_relay, token));
        self.vaddr_by_token.write().insert(token, vaddr);
        vaddr
    }

    /// Register a relay route and immediately transmit `FLAG_BIND` packets to `vx-relay` so our
    /// NAT-mapped UDP socket is bound to `session_token`.
    pub async fn bind_relay_route(
        &self,
        relay_udp: SocketAddr,
        token: u64,
    ) -> io::Result<SocketAddr> {
        let sock = self.socket()?;
        let vaddr = self.register_relay_route(relay_udp, token);
        let norm_relay = normalize_dest_for_socket(relay_udp, self.local_addr.is_ipv6());
        let bind_pkt = RelayDatagramHeader::encode(token, RelayDatagramHeader::FLAG_BIND, &[]);
        for _ in 0..2 {
            let _ = sock.send_to(&bind_pkt, norm_relay).await;
        }
        Ok(vaddr)
    }

    /// Transmit UDP hole-punch probes directly from this QUIC media socket to open NAT pinholes.
    pub async fn send_hole_punch(&self, peer_addr: SocketAddr, token: u64) {
        let Ok(sock) = self.socket() else {
            return;
        };
        let norm_peer = normalize_dest_for_socket(peer_addr, self.local_addr.is_ipv6());
        let punch = RelayDatagramHeader::encode(token, RelayDatagramHeader::FLAG_PUNCH, &[]);
        for _ in 0..3 {
            let _ = sock.send_to(&punch, norm_peer).await;
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
    }

    /// Discover the external NAT reflexive `SocketAddr` of THIS EXACT QUIC media socket via STUN.
    pub async fn probe_stun(
        &self,
        stun_server: SocketAddr,
        timeout: Duration,
    ) -> Result<SocketAddr> {
        let sock = self.socket()?;
        let norm_stun = normalize_dest_for_socket(stun_server, self.local_addr.is_ipv6());
        let mut tx_id = [0u8; 12];
        rand::rngs::OsRng.fill_bytes(&mut tx_id);
        let req = build_binding_request(tx_id);

        let (tx, mut rx) = oneshot::channel();
        self.stun_waiters.lock().insert(tx_id, tx);

        let per_try = (timeout / 2).max(Duration::from_millis(150));
        for _ in 0..2 {
            let _ = sock.send_to(&req, norm_stun).await;
            match tokio::time::timeout(per_try, &mut rx).await {
                Ok(Ok(mapped)) => return Ok(mapped),
                Ok(Err(_)) => break,
                Err(_) => continue,
            }
        }
        self.stun_waiters.lock().remove(&tx_id);
        Err(NetError::Stun(format!(
            "media-socket STUN probe to {stun_server} timed out"
        )))
    }
}

#[derive(Debug)]
struct MuxUdpPoller {
    sock: Arc<RelayMuxSocket>,
}

impl UdpPoller for MuxUdpPoller {
    fn poll_writable(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.sock.socket() {
            Ok(s) => s.poll_send_ready(cx),
            Err(_) => Poll::Ready(Ok(())),
        }
    }
}

impl AsyncUdpSocket for RelayMuxSocket {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn UdpPoller>> {
        Box::pin(MuxUdpPoller { sock: self })
    }

    fn try_send(&self, transmit: &Transmit) -> io::Result<()> {
        let Ok(sock) = self.socket() else {
            // Socket was intentionally released during shutdown; silently discard trailing packets.
            return Ok(());
        };
        if let Some(&(relay_udp, token)) = self.relay_by_vaddr.read().get(&transmit.destination) {
            let total_len = RelayDatagramHeader::SIZE + transmit.contents.len();
            if total_len <= 2048 {
                let mut stack_buf = [0u8; 2048];
                let hdr_bytes =
                    RelayDatagramHeader::encode(token, RelayDatagramHeader::FLAG_DATA, &[]);
                stack_buf[..RelayDatagramHeader::SIZE].copy_from_slice(&hdr_bytes);
                stack_buf[RelayDatagramHeader::SIZE..total_len].copy_from_slice(transmit.contents);
                let _ = sock.try_send_to(&stack_buf[..total_len], relay_udp)?;
                return Ok(());
            } else {
                let wrapped = RelayDatagramHeader::encode(
                    token,
                    RelayDatagramHeader::FLAG_DATA,
                    transmit.contents,
                );
                let _ = sock.try_send_to(&wrapped, relay_udp)?;
                return Ok(());
            }
        }

        let dst = normalize_dest_for_socket(transmit.destination, self.local_addr.is_ipv6());
        let _ = sock.try_send_to(transmit.contents, dst)?;
        Ok(())
    }

    fn poll_recv(
        &self,
        cx: &mut Context<'_>,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        if bufs.is_empty() || meta.is_empty() {
            return Poll::Ready(Ok(0));
        }
        let sock = match self.socket() {
            Ok(s) => s,
            Err(_) => return Poll::Pending,
        };

        let mut scratch = [0u8; 2048];
        loop {
            let mut rb = ReadBuf::new(&mut scratch);
            let from = match sock.poll_recv_from(cx, &mut rb) {
                Poll::Pending => return Poll::Pending,
                Poll::Ready(Err(e)) => return Poll::Ready(Err(e)),
                Poll::Ready(Ok(addr)) => addr,
            };
            let pkt = rb.filled();
            if pkt.is_empty() {
                continue;
            }

            // 1. Intercept RFC 5389 STUN Binding Success responses for live media-socket STUN probes.
            if pkt.len() >= 20
                && pkt[0] == 0x01
                && pkt[1] == 0x01
                && u32::from_be_bytes([pkt[4], pkt[5], pkt[6], pkt[7]]) == STUN_MAGIC_COOKIE
            {
                let mut tx_id = [0u8; 12];
                tx_id.copy_from_slice(&pkt[8..20]);
                if let Some(waiter) = self.stun_waiters.lock().remove(&tx_id) {
                    if let Ok(mapped) = parse_binding_response(pkt, &tx_id) {
                        let _ = waiter.send(mapped);
                    }
                }
                continue;
            }

            // 2. Intercept Velox RelayEnvelope packets (punch, bind-ack, or tunneled QUIC data).
            if pkt.len() >= RelayDatagramHeader::SIZE
                && pkt[0] == b'V'
                && pkt[1] == b'X'
                && pkt[3] == DatagramKind::RelayEnvelope as u8
            {
                if let Ok((hdr, inner_payload)) = RelayDatagramHeader::parse(pkt) {
                    let flags = hdr.flags.get();
                    if (flags & (RelayDatagramHeader::FLAG_PUNCH | RelayDatagramHeader::FLAG_BIND))
                        != 0
                    {
                        continue;
                    }
                    if (flags & RelayDatagramHeader::FLAG_DATA) != 0 && !inner_payload.is_empty() {
                        let token = hdr.session_token.get();
                        let vaddr = if let Some(&existing) = self.vaddr_by_token.read().get(&token)
                        {
                            existing
                        } else {
                            self.register_relay_route(from, token)
                        };
                        let copy_len = inner_payload.len().min(bufs[0].len());
                        bufs[0][..copy_len].copy_from_slice(&inner_payload[..copy_len]);
                        meta[0] = RecvMeta {
                            addr: vaddr,
                            len: copy_len,
                            stride: copy_len,
                            ecn: None,
                            dst_ip: None,
                        };
                        return Poll::Ready(Ok(1));
                    }
                }
                continue;
            }

            // 3. Normal direct QUIC UDP packet.
            let copy_len = pkt.len().min(bufs[0].len());
            bufs[0][..copy_len].copy_from_slice(&pkt[..copy_len]);
            meta[0] = RecvMeta {
                addr: from,
                len: copy_len,
                stride: copy_len,
                ecn: None,
                dst_ip: None,
            };
            return Poll::Ready(Ok(1));
        }
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.local_addr)
    }

    fn max_transmit_segments(&self) -> usize {
        1
    }

    fn max_receive_segments(&self) -> usize {
        1
    }

    fn may_fragment(&self) -> bool {
        true
    }
}
