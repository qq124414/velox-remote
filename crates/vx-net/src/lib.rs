pub mod abr;
pub mod discovery;
pub mod mux_socket;
pub mod pacer;
pub mod relay;
pub mod socket;
pub mod stun;
pub mod tls;
pub mod transport;
pub mod wol;

use thiserror::Error;

#[derive(Debug, Error)]
pub enum NetError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    #[error("protocol error: {0}")]
    Protocol(#[from] vx_protocol::ProtocolError),

    #[error("sync error: {0}")]
    Sync(#[from] vx_sync::SyncError),

    #[error("TLS/certificate error: {0}")]
    Tls(String),

    #[error("QUIC connect error: {0}")]
    Connect(String),

    #[error("QUIC connection closed: {0}")]
    Connection(String),

    #[error("authentication failed: {0}")]
    AuthFailed(String),

    #[error("STUN error: {0}")]
    Stun(String),

    #[error("target resolution failed: {0}")]
    Resolution(String),

    #[error("not connected")]
    NotConnected,
}

pub type Result<T> = std::result::Result<T, NetError>;

pub use abr::{AbrConfig, AbrController, AbrDecision, AbrSample};
pub use discovery::MdnsDiscovery;
pub use mux_socket::{is_relay_virtual_addr, RelayMuxSocket};
pub use pacer::{FramePacer, PacerConfig};
pub use relay::{RelayClient, RelaySessionClient};
pub use socket::{
    bind_dual_stack_udp, classify_peer_addr, enumerate_local_ips, ip_dial_priority, is_dialable_ip,
    TARGET_SOCKET_BUF_BYTES,
};
pub use stun::{
    build_binding_request, build_binding_success_response, discover_external_endpoint,
    parse_binding_request, parse_binding_response, STUN_MAGIC_COOKIE,
};
pub use tls::{build_client_config, build_server_config};
pub use transport::{
    ClientCallbacks, ConnectPlan, HostCallbacks, QuicClient, QuicHost, RelayConnectHint,
};
pub use wol::{build_magic_packet, parse_mac_address, send_local_wol};
