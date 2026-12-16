use std::time::{Duration, Instant};

use vx_state::{
    format_device_id_grouped, normalize_device_id, ConnectionKind, ConnectionState,
    DeviceCapabilities, DeviceRecord, EngineConfig, EngineState, IdentityManager,
    TelemetryAggregator,
};

#[test]
fn identity_persistence_pin_rotation_and_trust_tokens() {
    let tmp = std::env::temp_dir().join(format!("velox_state_test_{}.json", std::process::id()));
    let _ = std::fs::remove_file(&tmp);

    let mgr = IdentityManager::load_or_create(Some(tmp.clone()), Some("StudioMac".into()), None);
    let id = mgr.device_id();
    let pin1 = mgr.verify_pin();
    assert_eq!(id.len(), 9);
    assert_eq!(pin1.len(), 6);
    assert_eq!(format_device_id_grouped(&id).len(), 11);
    assert_eq!(normalize_device_id(&format_device_id_grouped(&id)), id);

    // Authorize with PIN succeeds, wrong PIN fails.
    assert!(mgr.authorize_client("987654321", &pin1, None));
    assert!(!mgr.authorize_client("987654321", "000000", None) || pin1 == "000000");

    // Rotate PIN & verify custom PIN.
    let pin2 = mgr.refresh_verify_pin();
    assert_eq!(pin2.len(), 6);
    assert!(mgr.set_verify_pin(Some("246810")).is_ok());
    assert!(mgr.authorize_client("987654321", "246810", None));
    assert!(!mgr.authorize_client("987654321", "111111", None));

    // Issue trust token -> authorizes even with wrong PIN!
    let token = mgr.issue_trust_token("987654321").unwrap();
    assert!(mgr.is_trusted("987 654 321"));
    assert!(mgr.authorize_client("987654321", "wrong", Some(&token)));

    // Reload from disk -> preserves device ID, custom PIN, and trusted peers!
    let mgr2 = IdentityManager::load_or_create(Some(tmp.clone()), None, None);
    assert_eq!(mgr2.device_id(), id);
    assert_eq!(mgr2.verify_pin(), "246810");
    assert!(mgr2.is_trusted("987654321"));
    assert!(mgr2.authorize_client("987654321", "wrong", Some(&token)));

    let _ = std::fs::remove_file(&tmp);
}

#[test]
fn telemetry_sliding_window_and_device_registry() {
    let agg = TelemetryAggregator::new(Duration::from_secs(1));
    agg.set_connection_state(ConnectionState::ConnectedLan);
    agg.set_display_config(2, 1, 3840, 2160, 120, true, false, true, true);
    agg.record_rtt_ms(2.5);
    agg.record_encode_latency_ms(3.2);
    agg.record_decode_latency_ms(1.8);
    agg.record_packet_stats(95, 5);

    let t0 = Instant::now();
    // Simulate 120 frames over 1 second, 50 KiB each (~48 Mbps).
    for i in 0..120u64 {
        agg.record_video_frame_at(
            t0 + Duration::from_micros(i * 8333),
            50_000,
            3840,
            2160,
            i % 20 == 0,
        );
    }

    let snap = agg.snapshot_at(t0 + Duration::from_millis(999));
    assert_eq!(snap.connection_state, ConnectionState::ConnectedLan);
    assert!(
        snap.current_fps >= 115.0 && snap.current_fps <= 125.0,
        "fps={}",
        snap.current_fps
    );
    assert!(
        snap.bitrate_mbps >= 45.0 && snap.bitrate_mbps <= 50.0,
        "mbps={}",
        snap.bitrate_mbps
    );
    assert!((snap.packet_loss_pct - 5.0).abs() < 0.01);
    assert_eq!(snap.fec_recovered_frames, 6);
    assert_eq!(snap.remote_width, 3840);
    assert_eq!(snap.remote_hz, 120);
    assert!(snap.virtual_display_on && snap.yuv444_on && snap.hdr_on);

    let state = EngineState::new(EngineConfig::default());
    state.devices.upsert(DeviceRecord {
        device_id: "123 456 789".into(),
        display_id: String::new(),
        name: "MacBook Pro".into(),
        os: "macos".into(),
        os_code: 1,
        addresses: vec!["192.168.1.42".into()],
        port: 47989,
        route_hint: ConnectionKind::Lan,
        online: true,
        trusted: false,
        capabilities: DeviceCapabilities::default(),
        mac_addrs: vec!["AA:BB:CC:DD:EE:FF".into()],
        rtt_ms: Some(1.4),
        last_seen_unix_ms: 0,
    });
    assert_eq!(
        state
            .devices
            .resolve_target_endpoint("123456789")
            .as_deref(),
        Some("192.168.1.42:47989")
    );
    let json = state.devices.to_json_string();
    assert!(json.contains("123456789"));
    assert!(json.contains("MacBook Pro"));
    assert!(json.contains("\"route_hint\":\"lan\""));
    assert!(json.contains("\"max_hz\":120"));
}
