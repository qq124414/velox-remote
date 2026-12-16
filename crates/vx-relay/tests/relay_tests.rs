use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use parking_lot::Mutex;
use tokio::net::UdpSocket;
use vx_net::{
    discover_external_endpoint, ClientCallbacks, ConnectPlan, HostCallbacks, QuicClient, QuicHost,
    RelayClient, RelayConnectHint,
};
use vx_protocol::{
    RelayDatagramHeader, RelayRequest, RelayResponse, VX_CODEC_HEVC, VX_FRAME_KEYFRAME,
};
use vx_relay::{RelayConfig, RelayServer};
use vx_state::{ConnectionState, EngineConfig, EngineState};
use vx_sync::{ClipboardBridge, TransferRegistry};

#[tokio::test]
async fn relay_directory_stun_and_udp_packet_forwarding() {
    let server = RelayServer::start(RelayConfig {
        control_addr: "127.0.0.1:0".parse().unwrap(),
        udp_addr: "127.0.0.1:0".parse().unwrap(),
        device_ttl: Duration::from_secs(60),
        session_ttl: Duration::from_secs(60),
    })
    .await
    .unwrap();

    let ctrl_addr = server.control_addr();
    let udp_addr = server.udp_addr();

    // 1. RFC 5389 STUN external endpoint discovery against vx-relay UDP socket
    let mapped = discover_external_endpoint(udp_addr, Duration::from_secs(2))
        .await
        .unwrap();
    assert!(mapped.ip().is_loopback());
    assert!(mapped.port() > 0);

    // 2. Register host device in directory
    let reg = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::RegisterDevice {
            device_id: "384920156".into(),
            name: "Gaming-Rig-RTX4090".into(),
            os: "windows".into(),
            os_code: 2,
            local_addrs: vec!["192.168.1.42:47989".into()],
            reflexive_udp_addr: Some("203.0.113.10:47989".into()),
            mac_addrs: vec!["AA:BB:CC:DD:EE:FF".into()],
            host_port: 47989,
            capabilities: 0b11_1111,
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    assert!(matches!(reg, RelayResponse::Registered { .. }));

    // 3. Heartbeat & ListOnlineDevices
    let hb = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::Heartbeat {
            device_id: "384920156".into(),
            local_addrs: vec![],
            reflexive_udp_addr: None,
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    assert_eq!(hb, RelayResponse::HeartbeatAck);

    let list = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::ListOnlineDevices,
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    let RelayResponse::OnlineDevices(devices) = list else {
        panic!("expected OnlineDevices");
    };
    assert_eq!(devices.len(), 1);
    assert_eq!(devices[0].device_id, "384920156");
    assert_eq!(devices[0].mac_addrs, vec!["AA:BB:CC:DD:EE:FF"]);

    // 4. LookupDevice allocates a relay session token
    let lookup = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::LookupDevice {
            target_device_id: "384 920 156".into(),
            requester_device_id: "111222333".into(),
            requester_addrs: vec!["10.0.0.5".into()],
            requester_reflexive_addr: Some("198.51.100.7:51000".into()),
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    let RelayResponse::LookupResult {
        found: true,
        entry: Some(entry),
        relay_token: Some(token),
        relay_udp_port,
        ..
    } = lookup
    else {
        panic!("expected found device with relay token");
    };
    assert_eq!(entry.name, "Gaming-Rig-RTX4090");
    assert_eq!(relay_udp_port, udp_addr.port());

    // 5. Two NAT-isolated UDP peers bind the same session_token and exchange packets via vx-relay
    let peer_a = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let peer_b = UdpSocket::bind("127.0.0.1:0").await.unwrap();

    let bind_pkt = RelayDatagramHeader::encode(token, RelayDatagramHeader::FLAG_BIND, &[]);
    peer_a.send_to(&bind_pkt, udp_addr).await.unwrap();
    peer_b.send_to(&bind_pkt, udp_addr).await.unwrap();

    let mut ack_buf = [0u8; 64];
    let (na, _) = tokio::time::timeout(Duration::from_secs(1), peer_a.recv_from(&mut ack_buf))
        .await
        .unwrap()
        .unwrap();
    let (nb, _) = tokio::time::timeout(Duration::from_secs(1), peer_b.recv_from(&mut ack_buf))
        .await
        .unwrap()
        .unwrap();
    assert!(RelayDatagramHeader::parse(&ack_buf[..na]).is_ok());
    assert!(RelayDatagramHeader::parse(&ack_buf[..nb]).is_ok());

    let msg_ab = RelayDatagramHeader::encode(
        token,
        RelayDatagramHeader::FLAG_DATA,
        b"velox-encrypted-quic-payload-A-to-B",
    );
    peer_a.send_to(&msg_ab, udp_addr).await.unwrap();
    let mut rx_b = [0u8; 256];
    let (n, _) = tokio::time::timeout(Duration::from_secs(1), peer_b.recv_from(&mut rx_b))
        .await
        .unwrap()
        .unwrap();
    let (hdr, body) = RelayDatagramHeader::parse(&rx_b[..n]).unwrap();
    assert_eq!(hdr.session_token.get(), token);
    assert_eq!(body, b"velox-encrypted-quic-payload-A-to-B");

    server.shutdown();
}

#[tokio::test]
async fn wan_quic_over_relay_tunnel_punch_notify_and_passwordless_trust_reconnect() {
    let server = RelayServer::start(RelayConfig {
        control_addr: "127.0.0.1:0".parse().unwrap(),
        udp_addr: "127.0.0.1:0".parse().unwrap(),
        device_ttl: Duration::from_secs(60),
        session_ttl: Duration::from_secs(60),
    })
    .await
    .unwrap();

    let ctrl_addr = server.control_addr();
    let udp_addr = server.udp_addr();

    let host_state = EngineState::new(EngineConfig {
        device_name: Some("WAN-Host".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let client_state = EngineState::new(EngineConfig {
        device_name: Some("WAN-Client".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });

    let rx_texts = Arc::new(Mutex::new(Vec::<String>::new()));
    let host = QuicHost::start(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        Arc::clone(&host_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks {
            on_inject_text: Some({
                let t = Arc::clone(&rx_texts);
                Arc::new(move |s| t.lock().push(s))
            }),
            ..Default::default()
        }),
    )
    .unwrap();

    // 1. Host attaches persistent signaling to vx-relay (STUN probe + 25s heartbeat + push listener)
    host.attach_relay_signaling(ctrl_addr, vec!["00:11:22:33:44:55".into()]);

    // Wait for registration + STUN reflexive address to appear in directory
    let host_id = host_state.identity.device_id();
    let mut registered = false;
    for _ in 0..30 {
        if let Ok(RelayResponse::OnlineDevices(list)) = RelayClient::send_request(
            ctrl_addr,
            &RelayRequest::ListOnlineDevices,
            Duration::from_secs(1),
        )
        .await
        {
            if let Some(entry) = list.iter().find(|d| d.device_id == host_id) {
                if entry.reflexive_addr.is_some() {
                    registered = true;
                    break;
                }
            }
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(
        registered,
        "host must register and publish STUN reflexive_addr on vx-relay"
    );

    // 2. Client looks up host via 9-digit Device ID -> triggers PunchNotify on host!
    let lookup = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::LookupDevice {
            target_device_id: host_id.clone(),
            requester_device_id: client_state.identity.device_id(),
            requester_addrs: vec![],
            requester_reflexive_addr: None,
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    let RelayResponse::LookupResult {
        found: true,
        relay_token: Some(token),
        relay_udp_port,
        punch_notified: true,
        ..
    } = lookup
    else {
        panic!("expected PunchNotify + relay_token from vx-relay");
    };
    assert_eq!(relay_udp_port, udp_addr.port());

    // Brief pause for host to process PunchNotify & bind relay route on its RelayMuxSocket
    tokio::time::sleep(Duration::from_millis(80)).await;

    // 3. Simulate symmetric NAT (direct_candidates empty!) -> FULL QUIC tunnels through vx-relay!
    let rx_frames = Arc::new(AtomicUsize::new(0));
    let client_cb = Arc::new(ClientCallbacks {
        on_video_frame: Some({
            let f = Arc::clone(&rx_frames);
            Arc::new(move |nal, _, _, _, _| {
                if nal.len() == 16_000 {
                    f.fetch_add(1, Ordering::SeqCst);
                }
            })
        }),
        ..Default::default()
    });

    let plan = ConnectPlan {
        direct_candidates: vec![], // forces pure QUIC-over-Relay tunnel!
        expected_host_device_id: Some(host_id.clone()),
        relay_hint: Some(RelayConnectHint {
            relay_udp_addr: udp_addr,
            relay_token: token,
        }),
        direct_race_timeout: Duration::from_millis(300),
    };

    let pin = host_state.identity.verify_pin();
    let client = QuicClient::connect_plan(
        plan,
        &pin,
        Arc::clone(&client_state),
        Arc::new(ClipboardBridge::new(false)),
        TransferRegistry::new(),
        Arc::clone(&client_cb),
        None,
    )
    .await
    .unwrap();

    assert_eq!(
        client_state.telemetry.snapshot().connection_state,
        ConnectionState::ConnectedRelay
    );
    // Verify host-issued trust_token was persisted indexed by 9-digit host_device_id!
    assert!(client_state.identity.trust_token_for(&host_id).is_some());

    // Stream real RS-FEC video + Unicode IME text OVER THE QUIC-OVER-RELAY TUNNEL!
    tokio::time::sleep(Duration::from_millis(50)).await;
    host.push_video_frame(
        Bytes::from(vec![0x77u8; 16_000]),
        2560,
        1440,
        1000,
        VX_CODEC_HEVC | VX_FRAME_KEYFRAME,
    )
    .unwrap();
    client.send_text("你好 QUIC-over-Relay 🚀".into()).unwrap();
    tokio::time::sleep(Duration::from_millis(120)).await;

    assert_eq!(rx_frames.load(Ordering::SeqCst), 1);
    assert_eq!(
        *rx_texts.lock(),
        vec!["你好 QUIC-over-Relay 🚀".to_string()]
    );
    client.disconnect();

    // 4. Reconnect PASSWORDLESS (empty PIN "") using persisted trust_token over a fresh relay token!
    let lookup2 = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::LookupDevice {
            target_device_id: host_id.clone(),
            requester_device_id: client_state.identity.device_id(),
            requester_addrs: vec![],
            requester_reflexive_addr: None,
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    let RelayResponse::LookupResult {
        relay_token: Some(token2),
        ..
    } = lookup2
    else {
        panic!("expected second relay token");
    };
    tokio::time::sleep(Duration::from_millis(80)).await;

    let plan2 = ConnectPlan {
        direct_candidates: vec![],
        expected_host_device_id: Some(host_id.clone()),
        relay_hint: Some(RelayConnectHint {
            relay_udp_addr: udp_addr,
            relay_token: token2,
        }),
        direct_race_timeout: Duration::from_millis(300),
    };
    let client_reauth = QuicClient::connect_plan(
        plan2,
        "", // EMPTY PIN — authenticated purely by persisted trust_token!
        Arc::clone(&client_state),
        Arc::new(ClipboardBridge::new(false)),
        TransferRegistry::new(),
        client_cb,
        None,
    )
    .await
    .expect("passwordless trust_token reconnect must succeed with empty PIN");
    assert_eq!(
        client_state.telemetry.snapshot().connection_state,
        ConnectionState::ConnectedRelay
    );

    // 5. Verify WOL relay dispatch reaches online peer cleanly
    let wol_resp = RelayClient::send_request(
        ctrl_addr,
        &RelayRequest::SendWolRelay {
            via_peer_device_id: host_id,
            mac_address: "AA:BB:CC:DD:EE:FF".into(),
            broadcast_addr: Some("127.0.0.1:9".into()),
        },
        Duration::from_secs(2),
    )
    .await
    .unwrap();
    assert!(matches!(
        wol_resp,
        RelayResponse::WolDispatched {
            dispatched: true,
            ..
        }
    ));

    client_reauth.disconnect();
    host.shutdown();
    server.shutdown();
}
