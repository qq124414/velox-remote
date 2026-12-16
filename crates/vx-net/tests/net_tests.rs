use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use parking_lot::Mutex;
use tokio::net::UdpSocket;
use vx_net::{
    build_binding_request, build_binding_success_response, discover_external_endpoint,
    parse_binding_request, parse_binding_response, AbrConfig, AbrController, AbrSample,
    ClientCallbacks, FramePacer, HostCallbacks, NetError, PacerConfig, QuicClient, QuicHost,
};
use vx_protocol::{
    InputKind, InputPacket, PliReason, VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_KEYFRAME,
    VX_FRAME_YUV444,
};
use vx_state::{EngineConfig, EngineState};
use vx_sync::ClipboardBridge;

#[tokio::test]
async fn quic_e2e_video_cursor_audio_input_clipboard_and_multimb_file() {
    let base = std::env::temp_dir().join(format!("vx_net_e2e_{}", std::process::id()));
    let host_rx_dir = base.join("host_rx");
    let client_src_dir = base.join("client_src");
    let _ = std::fs::remove_dir_all(&base);
    std::fs::create_dir_all(&host_rx_dir).unwrap();
    std::fs::create_dir_all(&client_src_dir).unwrap();

    let host_state = EngineState::new(EngineConfig {
        device_name: Some("Host-Studio".into()),
        os_type: Some("windows".into()),
        receive_dir: Some(host_rx_dir.to_string_lossy().into_owned()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let client_state = EngineState::new(EngineConfig {
        device_name: Some("Client-Mobile".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });

    let host_clip = Arc::new(ClipboardBridge::new(false));
    let client_clip = Arc::new(ClipboardBridge::new(false));

    let kf_requests = Arc::new(AtomicUsize::new(0));
    let injected_inputs = Arc::new(Mutex::new(Vec::<InputPacket>::new()));
    let host_rx_clipboard = Arc::new(Mutex::new(Vec::<String>::new()));
    let host_rx_mic = Arc::new(Mutex::new(Vec::<Vec<u8>>::new()));
    let host_audio_cfg = Arc::new(Mutex::new((false, false)));
    let host_disp_cfg = Arc::new(Mutex::new((0u32, 0u32, 0u32, false, false, false, false)));

    let host_cb = Arc::new(HostCallbacks {
        on_request_keyframe: Some({
            let k = Arc::clone(&kf_requests);
            Arc::new(move || {
                k.fetch_add(1, Ordering::SeqCst);
            })
        }),
        on_target_bitrate: None,
        on_configure_display: Some({
            let d = Arc::clone(&host_disp_cfg);
            Arc::new(move |_idx, w, h, hz, vd, pb, y444, hdr| {
                *d.lock() = (w, h, hz, vd, pb, y444, hdr);
            })
        }),
        on_inject_input: Some({
            let inp = Arc::clone(&injected_inputs);
            Arc::new(move |ev| {
                inp.lock().push(ev);
            })
        }),
        on_clipboard_text: Some({
            let c = Arc::clone(&host_rx_clipboard);
            Arc::new(move |txt| {
                c.lock().push(txt);
            })
        }),
        on_audio_packet: Some({
            let m = Arc::clone(&host_rx_mic);
            Arc::new(move |opus, _sr, _ch, _pts, is_mic| {
                if is_mic {
                    m.lock().push(opus.to_vec());
                }
            })
        }),
        on_configure_audio: Some({
            let a = Arc::clone(&host_audio_cfg);
            Arc::new(move |mute, mic| {
                *a.lock() = (mute, mic);
            })
        }),
        ..Default::default()
    });

    let host = QuicHost::start(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        Arc::clone(&host_state),
        Arc::clone(&host_clip),
        host_cb,
    )
    .unwrap();
    let host_addr = host.local_addr();
    let valid_pin = host_state.identity.verify_pin();
    let wrong_pin = if valid_pin == "000000" {
        "999999"
    } else {
        "000000"
    };

    // 1. Verify wrong PIN is cleanly rejected with AuthFailed!
    let bad = QuicClient::connect(
        host_addr,
        wrong_pin,
        Arc::clone(&client_state),
        Arc::clone(&client_clip),
        Arc::new(ClientCallbacks::default()),
    )
    .await;
    assert!(matches!(bad, Err(NetError::AuthFailed(_))));

    // 2. Connect with valid 6-digit PIN
    let rx_frames = Arc::new(Mutex::new(Vec::<(Vec<u8>, u32, u32, u32)>::new()));
    let rx_cursors = Arc::new(Mutex::new(Vec::<(f32, f32, u64, usize)>::new()));
    let rx_audio = Arc::new(Mutex::new(Vec::<Vec<u8>>::new()));
    let rx_clip = Arc::new(Mutex::new(Vec::<String>::new()));
    let rx_rumble = Arc::new(AtomicBool::new(false));

    let client_cb = Arc::new(ClientCallbacks {
        on_video_frame: Some({
            let f = Arc::clone(&rx_frames);
            Arc::new(move |nal, w, h, _pts, flags| {
                f.lock().push((nal.to_vec(), w, h, flags));
            })
        }),
        on_cursor_update: Some({
            let c = Arc::clone(&rx_cursors);
            Arc::new(move |x, y, _vis, hash, _w, _h, _hx, _hy, bgra| {
                c.lock().push((x, y, hash, bgra.len()));
            })
        }),
        on_audio_packet: Some({
            let a = Arc::clone(&rx_audio);
            Arc::new(move |opus, _sr, _ch, _pts, _mic| {
                a.lock().push(opus.to_vec());
            })
        }),
        on_clipboard_text: Some({
            let c = Arc::clone(&rx_clip);
            Arc::new(move |txt| {
                c.lock().push(txt);
            })
        }),
        on_rumble: Some({
            let r = Arc::clone(&rx_rumble);
            Arc::new(move |pad, lo, hi, dur| {
                if pad == 0 && lo > 0.5 && hi > 0.2 && dur == 250 {
                    r.store(true, Ordering::SeqCst);
                }
            })
        }),
        ..Default::default()
    });

    let client = QuicClient::connect(
        host_addr,
        &valid_pin,
        Arc::clone(&client_state),
        Arc::clone(&client_clip),
        client_cb,
    )
    .await
    .unwrap();

    // Wait briefly for host accept task to register active peer & initial IDR request
    tokio::time::sleep(Duration::from_millis(60)).await;
    assert!(host.is_peer_connected());
    assert!(kf_requests.load(Ordering::SeqCst) >= 1);

    // 3. Push video frames host -> client over RS-FEC + paced QUIC datagrams
    let frame1: Vec<u8> = (0..42_000usize).map(|i| (i * 13) as u8).collect();
    let frame2: Vec<u8> = (0..18_500usize).map(|i| (i * 7 + 3) as u8).collect();
    let flags = VX_CODEC_HEVC | VX_FRAME_KEYFRAME | VX_FRAME_YUV444 | VX_FRAME_HDR10;
    host.push_video_frame(Bytes::from(frame1.clone()), 3840, 2160, 1000, flags)
        .unwrap();
    tokio::time::sleep(Duration::from_millis(25)).await;
    host.push_video_frame(Bytes::from(frame2.clone()), 3840, 2160, 9333, VX_CODEC_HEVC)
        .unwrap();

    // 4. Push cursor twice with same shape_hash -> 1st has full BGRA, 2nd is hash-cached 0B!
    let cursor_bgra = vec![0xCCu8; 24 * 24 * 4];
    host.push_cursor(0.25, 0.75, true, 0xABCD_1234, 24, 24, 2, 2, &cursor_bgra)
        .unwrap();
    host.push_cursor(0.30, 0.80, true, 0xABCD_1234, 24, 24, 2, 2, &cursor_bgra)
        .unwrap();

    // 5. Bidirectional Opus audio + Host speaker mute & mic config + Rumble
    host.push_audio_packet(b"opus-host-frame-01", 48_000, 2, 10_000, false)
        .unwrap();
    client
        .push_mic_audio(b"opus-client-mic-01", 48_000, 1, 10_500)
        .unwrap();
    client.configure_audio(true, true).unwrap();
    client
        .configure_display(0, 2560, 1440, 170, true, true, true, true)
        .unwrap();
    host.send_rumble(0, 0.8, 0.4, 250).unwrap();

    // 6. Client -> Host input (pointer, reliable key, combo keys) & explicit PLI
    client.send_pointer(12.0, -4.0, 1, 0.0, -2.0, true).unwrap();
    client
        .send_pointer_action(0.75, 0.25, 1, 0.0, 0.0, false, true)
        .unwrap();
    client
        .send_pointer_action(0.75, 0.25, 0, 0.0, 0.0, false, true)
        .unwrap();
    client
        .send_input_reliable(InputPacket {
            kind: InputKind::Keyboard,
            code: 0x1E,
            modifiers: 0x02,
            pressed: true,
            ..Default::default()
        })
        .unwrap();
    client
        .send_input_reliable(InputPacket {
            kind: InputKind::Keyboard,
            code: 0x43,
            modifiers: 0x02,
            pressed: true,
            ..Default::default()
        })
        .unwrap();
    client
        .send_input_reliable(InputPacket {
            kind: InputKind::Keyboard,
            code: 0x43,
            modifiers: 0,
            pressed: false,
            ..Default::default()
        })
        .unwrap();
    client.send_combo_keys(vec![0x01, 0x02], 0x06).unwrap();
    client.request_keyframe(PliReason::DecoderReset).unwrap();

    // 7. Bidirectional clipboard sync
    host.push_clipboard_text("hello from mac host").unwrap();
    client
        .push_clipboard_text("reply from mobile client")
        .unwrap();

    // 8. Real multi-megabyte BLAKE3-verified file transfer over dedicated QUIC stream
    let src_file = client_src_dir.join("game_clip_2_4mb.dat");
    let file_data: Vec<u8> = (0..2_400_000usize)
        .map(|i| ((i.wrapping_mul(1103515245) + 12345) >> 16) as u8)
        .collect();
    std::fs::write(&src_file, &file_data).unwrap();
    client.send_file(&src_file, None).await.unwrap();

    // Wait briefly for async datagrams/control messages and ping-pong RTT probe
    tokio::time::sleep(Duration::from_millis(320)).await;

    // Verify all received streams!
    let frames = rx_frames.lock();
    assert_eq!(frames.len(), 2, "expected 2 RS-FEC video frames");
    assert_eq!(frames[0].0, frame1);
    assert_eq!(frames[0].1, 3840);
    assert_eq!(frames[0].3, flags);
    assert_eq!(frames[1].0, frame2);

    let cursors = rx_cursors.lock();
    assert_eq!(cursors.len(), 2);
    assert_eq!(
        cursors[0].3,
        cursor_bgra.len(),
        "first cursor carries full BGRA"
    );
    assert_eq!(
        cursors[1].3, 0,
        "second cursor with identical hash must be cached (0B)"
    );

    assert!(rx_audio.lock().iter().any(|p| p == b"opus-host-frame-01"));
    assert!(host_rx_mic
        .lock()
        .iter()
        .any(|p| p == b"opus-client-mic-01"));
    assert_eq!(*host_audio_cfg.lock(), (true, true));
    assert_eq!(
        *host_disp_cfg.lock(),
        (2560, 1440, 170, true, true, true, true)
    );
    assert!(rx_rumble.load(Ordering::SeqCst));
    assert!(kf_requests.load(Ordering::SeqCst) >= 2);
    assert!(rx_clip.lock().iter().any(|s| s == "hello from mac host"));
    assert!(host_rx_clipboard
        .lock()
        .iter()
        .any(|s| s == "reply from mobile client"));

    let inputs = injected_inputs.lock();
    assert!(inputs.iter().any(|e| e.kind == InputKind::PointerRel));
    assert!(inputs.iter().any(|e| e.kind == InputKind::MouseWheel));
    assert!(inputs
        .iter()
        .any(|e| e.kind == InputKind::Keyboard && e.code == 0x1E));
    assert!(inputs.iter().any(|e| {
        e.kind == InputKind::MouseButton
            && e.code == 1
            && e.pressed
            && e.x == 0.75
            && e.y == 0.25
            && e.tool_flags & (1 << 31) != 0
    }));
    assert!(inputs
        .iter()
        .any(|e| e.kind == InputKind::Keyboard && e.code == 0xA2 && e.pressed));
    assert!(inputs
        .iter()
        .any(|e| e.kind == InputKind::Keyboard && e.code == 0xA2 && !e.pressed));
    drop(inputs);

    // Verify received multi-MB file matches bit-for-bit
    let saved_file = host_rx_dir.join("game_clip_2_4mb.dat");
    assert_eq!(std::fs::read(&saved_file).unwrap(), file_data);

    // Verify real RTT telemetry was populated by Ping/Pong
    let client_snap = client_state.telemetry.snapshot();
    assert!(client_snap.network_rtt_ms > 0.0 && client_snap.network_rtt_ms < 50.0);

    client
        .send_input_reliable(InputPacket {
            kind: InputKind::Keyboard,
            code: 0x57,
            pressed: true,
            ..Default::default()
        })
        .unwrap();
    tokio::time::sleep(Duration::from_millis(25)).await;
    client.disconnect();
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert!(injected_inputs
        .lock()
        .iter()
        .any(|e| { e.kind == InputKind::Keyboard && e.code == 0x57 && !e.pressed }));
    host.shutdown();
    let _ = std::fs::remove_dir_all(&base);
}

#[tokio::test]
async fn frame_pacer_shapes_bursts_over_microsecond_budget() {
    let pacer = FramePacer::new(PacerConfig {
        target_fps: 120,
        budget_fraction: 0.60, // ~5000us spread for 120Hz
        min_spacing_us: 100,
        max_spread_us: 5000,
    });

    let shards: Vec<Bytes> = (0..12).map(|i| Bytes::from(vec![i as u8; 1200])).collect();
    let schedule = pacer.compute_schedule(shards.len());
    assert_eq!(schedule.len(), 12);
    assert_eq!(schedule[0], Duration::ZERO);
    // Monotonically spaced across ~5000us
    for w in schedule.windows(2) {
        assert!(w[1] > w[0]);
        let gap = w[1] - w[0];
        assert!(gap >= Duration::from_micros(400) && gap <= Duration::from_micros(550));
    }

    let timestamps = Arc::new(Mutex::new(Vec::<Instant>::new()));
    let ts_clone = Arc::clone(&timestamps);
    let started = Instant::now();
    pacer
        .pace_send(&shards, |_shard| -> std::result::Result<(), ()> {
            ts_clone.lock().push(Instant::now());
            Ok(())
        })
        .await
        .unwrap();
    let total_elapsed = started.elapsed();

    let recorded = timestamps.lock();
    assert_eq!(recorded.len(), 12);
    // Wall-clock burst spread should be at least ~4ms (not dumped in <0.1ms microburst)
    assert!(
        total_elapsed >= Duration::from_micros(4000),
        "pacer dumped burst too fast: {:?}",
        total_elapsed
    );
}

#[test]
fn abr_controller_reacts_to_loss_and_recovers_on_clean_link() {
    let mut abr = AbrController::new(AbrConfig {
        min_kbps: 4_000,
        max_kbps: 100_000,
        initial_kbps: 50_000,
        desired_fps: 120,
        min_fps: 60,
        min_fec_ratio: 0.15,
        max_fec_ratio: 0.45,
        idle_vrr_timeout_ms: 1500,
        idle_vrr_fps: 10,
    });

    // Establish clean baseline RTT
    let base = abr.evaluate(AbrSample {
        rtt_ms: 4.0,
        packet_loss_pct: 0.0,
        decode_latency_ms: 2.0,
        unrecoverable_losses: 0,
    });
    assert_eq!(base.target_kbps, 50_000);

    // Severe loss -> drops bitrate multiplicatively & boosts FEC parity!
    let congested = abr.evaluate(AbrSample {
        rtt_ms: 30.0,
        packet_loss_pct: 8.0,
        decode_latency_ms: 2.5,
        unrecoverable_losses: 1,
    });
    assert!(congested.changed);
    assert!(congested.target_kbps < 42_000);
    assert!(congested.fec_parity_ratio > 0.30);

    // Clean network -> recovers bitrate smoothly & relaxes FEC overhead
    let mut cur = congested;
    for _ in 0..8 {
        cur = abr.evaluate(AbrSample {
            rtt_ms: 4.2,
            packet_loss_pct: 0.0,
            decode_latency_ms: 2.0,
            unrecoverable_losses: 0,
        });
    }
    assert!(cur.target_kbps > congested.target_kbps);
    assert!(cur.fec_parity_ratio < congested.fec_parity_ratio);
}

#[tokio::test]
async fn rfc5389_stun_ipv4_ipv6_wire_and_live_udp_discovery() {
    // 1. Wire round-trip for both IPv4 and IPv6 XOR-MAPPED-ADDRESS
    let tx_id = [1u8, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
    let req = build_binding_request(tx_id);
    assert_eq!(parse_binding_request(&req), Some(tx_id));

    let v4_peer = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(203, 0, 113, 42)), 54321);
    let v4_resp = build_binding_success_response(tx_id, v4_peer);
    assert_eq!(parse_binding_response(&v4_resp, &tx_id).unwrap(), v4_peer);

    let v6_peer = SocketAddr::new(
        IpAddr::V6("2001:db8::42:99".parse::<Ipv6Addr>().unwrap()),
        47989,
    );
    let v6_resp = build_binding_success_response(tx_id, v6_peer);
    assert_eq!(parse_binding_response(&v6_resp, &tx_id).unwrap(), v6_peer);

    // 2. Live UDP STUN responder test
    let server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let server_addr = server.local_addr().unwrap();
    let srv_task = tokio::spawn(async move {
        let mut buf = [0u8; 256];
        if let Ok((n, from)) = server.recv_from(&mut buf).await {
            if let Some(id) = parse_binding_request(&buf[..n]) {
                let resp = build_binding_success_response(id, from);
                let _ = server.send_to(&resp, from).await;
            }
        }
    });

    let mapped = discover_external_endpoint(server_addr, Duration::from_secs(2))
        .await
        .unwrap();
    assert_eq!(mapped.ip(), IpAddr::V4(Ipv4Addr::LOCALHOST));
    assert!(mapped.port() > 0);
    let _ = srv_task.await;
}

#[tokio::test]
async fn multi_client_fanout_view_only_isolation_and_disconnect_counts() {
    use vx_protocol::ClientCapabilities;

    let host_state = EngineState::new(EngineConfig {
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let c1_state = EngineState::new(EngineConfig {
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let c2_state = EngineState::new(EngineConfig {
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    c2_state.set_client_capabilities(ClientCapabilities {
        view_only: true,
        ..Default::default()
    });

    let texts_rx = Arc::new(Mutex::new(Vec::<String>::new()));
    let disc_counts = Arc::new(Mutex::new(Vec::<u32>::new()));

    let host = QuicHost::start(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        Arc::clone(&host_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks {
            on_inject_text: Some({
                let t = Arc::clone(&texts_rx);
                Arc::new(move |s| t.lock().push(s))
            }),
            on_client_disconnected: Some({
                let d = Arc::clone(&disc_counts);
                Arc::new(move |rem| d.lock().push(rem))
            }),
            ..Default::default()
        }),
    )
    .unwrap();
    let pin = host_state.identity.verify_pin();
    let addr = host.local_addr();

    let f1 = Arc::new(AtomicUsize::new(0));
    let f2 = Arc::new(AtomicUsize::new(0));
    let client1 = QuicClient::connect(
        addr,
        &pin,
        Arc::clone(&c1_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(ClientCallbacks {
            on_video_frame: Some({
                let f = Arc::clone(&f1);
                Arc::new(move |_, _, _, _, _| {
                    f.fetch_add(1, Ordering::SeqCst);
                })
            }),
            ..Default::default()
        }),
    )
    .await
    .unwrap();
    let client2 = QuicClient::connect(
        addr,
        &pin,
        Arc::clone(&c2_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(ClientCallbacks {
            on_video_frame: Some({
                let f = Arc::clone(&f2);
                Arc::new(move |_, _, _, _, _| {
                    f.fetch_add(1, Ordering::SeqCst);
                })
            }),
            ..Default::default()
        }),
    )
    .await
    .unwrap();

    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(host.connected_peer_count(), 2);

    // Video fans out simultaneously to BOTH controlling & view-only clients!
    host.push_video_frame(
        Bytes::from(vec![0x33u8; 8192]),
        1920,
        1080,
        100,
        VX_CODEC_HEVC | VX_FRAME_KEYFRAME,
    )
    .unwrap();
    // Controlling client text injects; view-only client text is ignored!
    client1.send_text("from-controller".into()).unwrap();
    client2.send_text("from-spectator-blocked".into()).unwrap();

    tokio::time::sleep(Duration::from_millis(120)).await;
    assert_eq!(f1.load(Ordering::SeqCst), 1);
    assert_eq!(f2.load(Ordering::SeqCst), 1);
    let injected = texts_rx.lock().clone();
    assert_eq!(injected, vec!["from-controller".to_string()]);

    // Disconnecting spectator leaves 1 client; disconnecting controller leaves 0!
    client2.disconnect();
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(host.connected_peer_count(), 1);
    client1.disconnect();
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(host.connected_peer_count(), 0);
    assert_eq!(*disc_counts.lock(), vec![1, 0]);

    host.shutdown();
}

#[test]
fn idle_vrr_throttles_static_screen_and_snaps_back_on_input() {
    let mut abr = AbrController::new(AbrConfig {
        desired_fps: 120,
        idle_vrr_timeout_ms: 1500,
        idle_vrr_fps: 10,
        ..Default::default()
    });
    let t0 = Instant::now();
    assert!(abr.notify_activity_at(true, t0).is_none());
    // Still active at 1.0s
    assert!(abr
        .notify_activity_at(false, t0 + Duration::from_millis(1000))
        .is_none());
    // Drops to 10Hz power-saving at 1.6s idle!
    let idle = abr
        .notify_activity_at(false, t0 + Duration::from_millis(1600))
        .expect("should enter idle VRR at 1.6s");
    assert!(idle.idle_vrr_active);
    assert_eq!(idle.target_fps, 10);

    // Snaps back to full 120Hz in 0ms on user input / dirty frame!
    let wake = abr
        .notify_activity_at(true, t0 + Duration::from_millis(1605))
        .expect("must wake immediately on input");
    assert!(!wake.idle_vrr_active);
    assert_eq!(wake.target_fps, 120);
}

#[test]
fn wol_magic_packet_parsing_and_framing() {
    use vx_net::{build_magic_packet, parse_mac_address};

    let mac = parse_mac_address("AA:BB:CC:DD:EE:FF").unwrap();
    assert_eq!(mac, [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
    assert_eq!(parse_mac_address("aa-bb-cc-dd-ee-ff").unwrap(), mac);
    assert_eq!(parse_mac_address("AABBCCDDEEFF").unwrap(), mac);
    assert!(parse_mac_address("invalid").is_err());

    let pkt = build_magic_packet(mac);
    assert_eq!(pkt.len(), 102);
    assert_eq!(&pkt[0..6], &[0xFF; 6]);
    for i in 0..16 {
        assert_eq!(&pkt[6 + i * 6..12 + i * 6], &mac);
    }
}

#[test]
fn dialable_ip_filters_clash_tun_and_link_local_and_prioritizes_lan() {
    use vx_net::{ip_dial_priority, is_dialable_ip};

    let blocked: [&str; 8] = [
        "127.0.0.1",
        "0.0.0.0",
        "169.254.12.34",
        "198.18.0.1",
        "198.19.255.42",
        "::1",
        "fe80::1",
        "fdfe:dcba:9876::1",
    ];
    for raw in blocked {
        let ip: IpAddr = raw.parse().unwrap();
        assert!(!is_dialable_ip(ip), "expected {raw} to be excluded");
    }

    let lan_v4: IpAddr = "192.168.1.11".parse().unwrap();
    let tailscale_v4: IpAddr = "100.64.0.12".parse().unwrap();
    let global_v6: IpAddr = "2408:8352:3800:3386::1".parse().unwrap();
    let ula_v6: IpAddr = "fd12:3456:789a::1".parse().unwrap();

    for ip in [lan_v4, tailscale_v4, global_v6, ula_v6] {
        assert!(is_dialable_ip(ip), "expected {ip} to be dialable");
    }
    assert!(ip_dial_priority(lan_v4) < ip_dial_priority(tailscale_v4));
    assert!(ip_dial_priority(tailscale_v4) < ip_dial_priority(global_v6));
    assert!(ip_dial_priority(global_v6) < ip_dial_priority(ula_v6));
}

#[tokio::test]
async fn dual_stack_host_accepts_ipv4_client_and_reports_auth_failed_cleanly() {
    let host_state = EngineState::new(EngineConfig {
        device_name: Some("DualStack-Host".into()),
        os_type: Some("macos".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let client_state = EngineState::new(EngineConfig {
        device_name: Some("DualStack-Client".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });

    let host = QuicHost::start(
        SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0),
        Arc::clone(&host_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks::default()),
    )
    .unwrap();
    let port = host.local_addr().port();
    let target_v4 = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
    let valid_pin = host_state.identity.verify_pin();
    let wrong_pin = if valid_pin == "000000" {
        "999999"
    } else {
        "000000"
    };

    let bad = QuicClient::connect(
        target_v4,
        wrong_pin,
        Arc::clone(&client_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(ClientCallbacks::default()),
    )
    .await;
    assert!(
        matches!(bad, Err(NetError::AuthFailed(_))),
        "expected AuthFailed on wrong PIN over dual-stack IPv4, got: {:?}",
        bad.err()
    );

    let ok = QuicClient::connect(
        target_v4,
        &valid_pin,
        Arc::clone(&client_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(ClientCallbacks::default()),
    )
    .await
    .expect("dual-stack host should accept valid PIN from IPv4 client");
    ok.disconnect();
    host.shutdown();
}

#[tokio::test]
async fn second_host_cannot_hijack_same_udp_port_and_rebind_succeeds_after_shutdown() {
    let state1 = EngineState::new(EngineConfig {
        device_name: Some("Host-1".into()),
        os_type: Some("windows".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let state2 = EngineState::new(EngineConfig {
        device_name: Some("Host-2".into()),
        os_type: Some("windows".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });

    let host1 = QuicHost::start(
        SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0),
        Arc::clone(&state1),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks::default()),
    )
    .unwrap();
    let bound_port = host1.local_addr().port();

    // A second host attempting to bind the exact same port must fail instead of silently hijacking packets.
    let conflict = QuicHost::start(
        SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), bound_port),
        Arc::clone(&state2),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks::default()),
    );
    assert!(
        conflict.is_err(),
        "second QuicHost must not share/hijack the same UDP port {bound_port}"
    );

    // After clean shutdown_and_release(), rebinding the same port must succeed immediately.
    host1.shutdown_and_release().await;
    let host2 = QuicHost::start(
        SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), bound_port),
        Arc::clone(&state2),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks::default()),
    )
    .expect("rebinding port after shutdown_and_release must succeed");
    host2.shutdown_and_release().await;
}

#[tokio::test]
async fn host_does_not_emit_connection_changed_and_streams_large_video_frames_cleanly() {
    use vx_state::ConnectionState;

    let host_state = EngineState::new(EngineConfig {
        device_name: Some("Host-NoPopup".into()),
        os_type: Some("macos".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });
    let client_state = EngineState::new(EngineConfig {
        device_name: Some("Client-Viewer".into()),
        os_type: Some("ohos".into()),
        enable_os_clipboard: Some(false),
        ..Default::default()
    });

    let host = QuicHost::start(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        Arc::clone(&host_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(HostCallbacks::default()),
    )
    .unwrap();
    let pin = host_state.identity.verify_pin();
    let addr = host.local_addr();

    let rx_frames = Arc::new(AtomicUsize::new(0));
    let rx_bytes = Arc::new(AtomicUsize::new(0));
    let client = QuicClient::connect(
        addr,
        &pin,
        Arc::clone(&client_state),
        Arc::new(ClipboardBridge::new(false)),
        Arc::new(ClientCallbacks {
            on_video_frame: Some({
                let f = Arc::clone(&rx_frames);
                let b = Arc::clone(&rx_bytes);
                Arc::new(move |nal, _, _, _, _| {
                    f.fetch_add(1, Ordering::SeqCst);
                    b.fetch_add(nal.len(), Ordering::SeqCst);
                })
            }),
            ..Default::default()
        }),
    )
    .await
    .unwrap();

    tokio::time::sleep(Duration::from_millis(80)).await;

    // Host must NOT set client connection_state or emit ConnectionChanged (which popped host stream window).
    let host_snap = host_state.telemetry.snapshot();
    assert_eq!(host_snap.connected_clients, 1);
    assert_eq!(host_snap.connection_state, ConnectionState::Disconnected);
    let host_events_json = host_state.drain_events_json();
    assert!(
        !host_events_json.contains("\"connection_changed\""),
        "QuicHost must never emit connection_changed to its own UI, got: {host_events_json}"
    );

    // Client MUST emit ConnectionChanged.
    let client_events_json = client_state.drain_events_json();
    assert!(
        client_events_json.contains("\"connection_changed\""),
        "QuicClient must emit connection_changed on connect, got: {client_events_json}"
    );

    // Push a realistic 120 KiB IDR keyframe + 2 delta frames; all must arrive cleanly under QUIC MTU.
    let idr = Bytes::from(vec![0xABu8; 120 * 1024]);
    let delta = Bytes::from(vec![0xCDu8; 16 * 1024]);
    host.push_video_frame(idr.clone(), 2560, 1440, 1000, VX_CODEC_HEVC | VX_FRAME_KEYFRAME)
        .unwrap();
    tokio::time::sleep(Duration::from_millis(25)).await;
    host.push_video_frame(delta.clone(), 2560, 1440, 2000, VX_CODEC_HEVC)
        .unwrap();
    tokio::time::sleep(Duration::from_millis(25)).await;
    host.push_video_frame(delta.clone(), 2560, 1440, 3000, VX_CODEC_HEVC)
        .unwrap();

    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(rx_frames.load(Ordering::SeqCst), 3);
    assert_eq!(
        rx_bytes.load(Ordering::SeqCst),
        idr.len() + delta.len() * 2
    );

    client.disconnect();
    host.shutdown_and_release().await;
}
