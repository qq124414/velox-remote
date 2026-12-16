use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::mpsc;
use vx_protocol::{
    decode_framed, encode_framed, RelayPush, RelayRequest, RelayResponse, MAX_CONTROL_MESSAGE_BYTES,
};

use crate::socket::{bind_dual_stack_udp, TARGET_SOCKET_BUF_BYTES};
use crate::tls::build_client_config;
use crate::{NetError, Result};

/// One-shot QUIC signaling client for communicating with `vx-relay`.
pub struct RelayClient;

impl RelayClient {
    pub async fn send_request(
        relay_addr: SocketAddr,
        request: &RelayRequest,
        timeout: Duration,
    ) -> Result<RelayResponse> {
        let session = RelaySessionClient::connect(relay_addr, timeout).await?;
        let resp = session.request(request, timeout).await?;
        session.close();
        Ok(resp)
    }
}

/// Persistent QUIC signaling session to `vx-relay` that supports both RPC requests
/// (`RegisterDevice`, `Heartbeat`, `LookupDevice`, `SendWolRelay`) and incoming server-pushed
/// notifications (`RelayPush::PunchNotify`, `RelayPush::WolBroadcast`).
pub struct RelaySessionClient {
    endpoint: quinn::Endpoint,
    conn: quinn::Connection,
    push_rx: parking_lot::Mutex<Option<mpsc::UnboundedReceiver<RelayPush>>>,
    push_task: tokio::task::JoinHandle<()>,
}

impl RelaySessionClient {
    pub async fn connect(relay_addr: SocketAddr, timeout: Duration) -> Result<Self> {
        let bind_addr = match relay_addr {
            SocketAddr::V4(_) => SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0),
            SocketAddr::V6(_) => SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0),
        };
        let udp = bind_dual_stack_udp(bind_addr, TARGET_SOCKET_BUF_BYTES / 8)?;
        let mut endpoint = quinn::Endpoint::new(
            quinn::EndpointConfig::default(),
            None,
            udp,
            Arc::new(quinn::TokioRuntime),
        )?;
        endpoint.set_default_client_config(build_client_config()?);

        let conn = tokio::time::timeout(
            timeout,
            endpoint
                .connect(relay_addr, "velox.local")
                .map_err(|e| NetError::Connect(e.to_string()))?,
        )
        .await
        .map_err(|_| NetError::Connect(format!("relay connect to {relay_addr} timed out")))?
        .map_err(|e| NetError::Connect(e.to_string()))?;

        let (push_tx, push_rx) = mpsc::unbounded_channel();
        let push_conn = conn.clone();
        let push_task = tokio::spawn(async move {
            while let Ok(mut uni) = push_conn.accept_uni().await {
                let mut len_buf = [0u8; 4];
                if uni.read_exact(&mut len_buf).await.is_err() {
                    continue;
                }
                let len = u32::from_be_bytes(len_buf) as usize;
                if len == 0 || len > MAX_CONTROL_MESSAGE_BYTES {
                    continue;
                }
                let mut body = vec![0u8; len];
                if uni.read_exact(&mut body).await.is_err() {
                    continue;
                }
                if let Ok(push) = decode_framed::<RelayPush>(&body) {
                    if push_tx.send(push).is_err() {
                        break;
                    }
                }
            }
        });

        Ok(Self {
            endpoint,
            conn,
            push_rx: parking_lot::Mutex::new(Some(push_rx)),
            push_task,
        })
    }

    pub fn take_push_receiver(&self) -> Option<mpsc::UnboundedReceiver<RelayPush>> {
        self.push_rx.lock().take()
    }

    pub async fn request(
        &self,
        request: &RelayRequest,
        timeout: Duration,
    ) -> Result<RelayResponse> {
        let fut = async {
            let (mut send, mut recv) = self
                .conn
                .open_bi()
                .await
                .map_err(|e| NetError::Connection(e.to_string()))?;
            let framed = encode_framed(request)?;
            send.write_all(&framed)
                .await
                .map_err(|e| NetError::Connection(e.to_string()))?;
            let _ = send.finish();

            let mut len_buf = [0u8; 4];
            recv.read_exact(&mut len_buf)
                .await
                .map_err(|e| NetError::Connection(e.to_string()))?;
            let len = u32::from_be_bytes(len_buf) as usize;
            if len > MAX_CONTROL_MESSAGE_BYTES {
                return Err(NetError::Protocol(
                    vx_protocol::ProtocolError::PayloadTooLarge {
                        actual: len,
                        limit: MAX_CONTROL_MESSAGE_BYTES,
                    },
                ));
            }
            let mut body = vec![0u8; len];
            recv.read_exact(&mut body)
                .await
                .map_err(|e| NetError::Connection(e.to_string()))?;
            Ok::<RelayResponse, NetError>(decode_framed(&body)?)
        };
        tokio::time::timeout(timeout, fut)
            .await
            .map_err(|_| NetError::Connect("relay RPC timed out".into()))?
    }

    pub fn close(&self) {
        self.push_task.abort();
        self.conn.close(0u32.into(), b"done");
        self.endpoint.close(0u32.into(), b"done");
    }
}

impl Drop for RelaySessionClient {
    fn drop(&mut self) {
        self.close();
    }
}
