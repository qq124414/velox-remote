use vx_input::{
    apply_pointer_acceleration, map_direct_touch, GamepadButtons, GamepadMapper, MouseButtons,
    TouchConfig, TouchMode, TouchPhase, TouchPhysicsEngine,
};
use vx_protocol::InputKind;

#[test]
fn trackpad_tap_two_finger_right_click_and_drag_lock() {
    let mut engine = TouchPhysicsEngine::new(TouchConfig::default());

    // 1. Single-finger quick tap -> Left Click down + up
    assert!(engine
        .feed_touch(
            TouchMode::Trackpad,
            1,
            TouchPhase::Down,
            100.0,
            100.0,
            400.0,
            800.0,
            1000
        )
        .is_empty());
    let click = engine.feed_touch(
        TouchMode::Trackpad,
        1,
        TouchPhase::Up,
        102.0,
        101.0,
        400.0,
        800.0,
        1080,
    );
    assert_eq!(click.len(), 2);
    assert_eq!(click[0].kind, InputKind::MouseButton);
    assert_eq!(click[0].code, MouseButtons::LEFT);
    assert!(click[0].pressed);
    assert!(!click[1].pressed);

    // 2. Tap-and-a-half drag-lock within 320ms window
    assert!(engine
        .feed_touch(
            TouchMode::Trackpad,
            2,
            TouchPhase::Down,
            102.0,
            101.0,
            400.0,
            800.0,
            1200
        )
        .is_empty());
    let drag_move = engine.feed_touch(
        TouchMode::Trackpad,
        2,
        TouchPhase::Move,
        120.0,
        101.0,
        400.0,
        800.0,
        1216,
    );
    assert!(engine.is_drag_lock_active());
    assert!(drag_move
        .iter()
        .any(|e| e.kind == InputKind::MouseButton && e.code == MouseButtons::LEFT && e.pressed));
    assert!(drag_move
        .iter()
        .any(|e| e.kind == InputKind::PointerRel && e.x > 0.0));

    let drag_up = engine.feed_touch(
        TouchMode::Trackpad,
        2,
        TouchPhase::Up,
        120.0,
        101.0,
        400.0,
        800.0,
        1300,
    );
    assert!(!engine.is_drag_lock_active());
    assert_eq!(drag_up.len(), 1);
    assert_eq!(drag_up[0].kind, InputKind::MouseButton);
    assert_eq!(drag_up[0].code, MouseButtons::LEFT);
    assert!(!drag_up[0].pressed);

    // 3. Two-finger tap -> Right Click
    engine.feed_touch(
        TouchMode::Trackpad,
        10,
        TouchPhase::Down,
        100.0,
        200.0,
        400.0,
        800.0,
        2000,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        11,
        TouchPhase::Down,
        140.0,
        200.0,
        400.0,
        800.0,
        2010,
    );
    assert!(engine
        .feed_touch(
            TouchMode::Trackpad,
            10,
            TouchPhase::Up,
            101.0,
            200.0,
            400.0,
            800.0,
            2090
        )
        .is_empty());
    let rclick = engine.feed_touch(
        TouchMode::Trackpad,
        11,
        TouchPhase::Up,
        141.0,
        201.0,
        400.0,
        800.0,
        2100,
    );
    assert_eq!(rclick.len(), 2);
    assert_eq!(rclick[0].code, MouseButtons::RIGHT);
    assert!(rclick[0].pressed);
    assert!(!rclick[1].pressed);
}

#[test]
fn trackpad_pointer_acceleration_curve_is_nonlinear_and_monotonic() {
    let (slow_x, _) = apply_pointer_acceleration(1.0, 0.0, 0.016, 1.0); // ~62 px/s
    let (med_x, _) = apply_pointer_acceleration(12.0, 0.0, 0.016, 1.0); // ~750 px/s
    let (fast_x, _) = apply_pointer_acceleration(35.0, 0.0, 0.016, 1.0); // ~2187 px/s

    let slow_gain = slow_x / 1.0;
    let med_gain = med_x / 12.0;
    let fast_gain = fast_x / 35.0;

    assert!(slow_gain < med_gain && med_gain < fast_gain);
    assert!(slow_gain >= 0.80 && slow_gain <= 1.20);
    assert!(fast_gain > 2.2 && fast_gain <= 2.9);
}

#[test]
fn trackpad_two_finger_exponential_decay_inertia_trajectory() {
    let mut engine = TouchPhysicsEngine::new(TouchConfig {
        inertia_decay_rate: 4.0,
        inertia_min_velocity: 0.1,
        ..Default::default()
    });

    // Two-finger rapid upward flick
    engine.feed_touch(
        TouchMode::Trackpad,
        1,
        TouchPhase::Down,
        200.0,
        400.0,
        400.0,
        800.0,
        0,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        2,
        TouchPhase::Down,
        240.0,
        400.0,
        400.0,
        800.0,
        0,
    );

    let mut active_scroll_y = 0.0f32;
    for step in 1..=6u64 {
        let t = step * 8; // 125 Hz touch sampling
        let y = 400.0 - (step as f32) * 24.0;
        let ev1 = engine.feed_touch(
            TouchMode::Trackpad,
            1,
            TouchPhase::Move,
            200.0,
            y,
            400.0,
            800.0,
            t,
        );
        let ev2 = engine.feed_touch(
            TouchMode::Trackpad,
            2,
            TouchPhase::Move,
            240.0,
            y,
            400.0,
            800.0,
            t,
        );
        for e in ev1.into_iter().chain(ev2) {
            if e.kind == InputKind::MouseWheel {
                active_scroll_y += e.y;
            }
        }
    }
    assert!(
        active_scroll_y < -2.0,
        "expected active upward scroll deltas"
    );

    // Release both fingers -> triggers exponential-decay inertia
    engine.feed_touch(
        TouchMode::Trackpad,
        1,
        TouchPhase::Up,
        200.0,
        256.0,
        400.0,
        800.0,
        50,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        2,
        TouchPhase::Up,
        240.0,
        256.0,
        400.0,
        800.0,
        50,
    );
    assert!(engine.is_inertia_active());
    let (_, initial_vy) = engine.inertia_velocity();
    assert!(initial_vy.abs() > 10.0);

    // Tick at 120Hz (8ms intervals) and verify exact exponential decay trajectory!
    let mut prev_delta_mag = f32::MAX;
    let mut inertia_steps = 0usize;
    let mut total_inertia_scroll = 0.0f32;
    let mut t = 50u64;
    while engine.is_inertia_active() && t < 3000 {
        t += 8;
        let evs = engine.tick_inertia(t);
        for e in evs {
            assert_eq!(e.kind, InputKind::MouseWheel);
            let mag = e.y.abs();
            assert!(
                mag <= prev_delta_mag + 1e-4,
                "inertia delta must decay monotonically: prev={} curr={}",
                prev_delta_mag,
                mag
            );
            prev_delta_mag = mag;
            total_inertia_scroll += e.y;
            inertia_steps += 1;
        }
    }

    assert!(
        !engine.is_inertia_active(),
        "inertia must cleanly converge to zero"
    );
    assert!(
        inertia_steps >= 20,
        "expected smooth multi-frame inertia coast"
    );
    // Analytical total integral of v0 * exp(-lambda * t) from 0..inf = v0 / lambda
    let expected_total = initial_vy / 4.0;
    assert!(
        (total_inertia_scroll - expected_total).abs() < 0.15,
        "integral mismatch: got={}, expected={}",
        total_inertia_scroll,
        expected_total
    );

    // Verify new touch immediately interrupts active inertia.
    engine.feed_touch(
        TouchMode::Trackpad,
        3,
        TouchPhase::Down,
        200.0,
        400.0,
        400.0,
        800.0,
        4000,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        4,
        TouchPhase::Down,
        240.0,
        400.0,
        400.0,
        800.0,
        4000,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        3,
        TouchPhase::Move,
        200.0,
        300.0,
        400.0,
        800.0,
        4010,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        4,
        TouchPhase::Move,
        240.0,
        300.0,
        400.0,
        800.0,
        4010,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        3,
        TouchPhase::Up,
        200.0,
        300.0,
        400.0,
        800.0,
        4016,
    );
    engine.feed_touch(
        TouchMode::Trackpad,
        4,
        TouchPhase::Up,
        240.0,
        300.0,
        400.0,
        800.0,
        4016,
    );
    assert!(engine.is_inertia_active());
    engine.feed_touch(
        TouchMode::Trackpad,
        5,
        TouchPhase::Down,
        100.0,
        100.0,
        400.0,
        800.0,
        4030,
    );
    assert!(!engine.is_inertia_active());
}

#[test]
fn direct_touch_letterbox_mapping_and_gamepad_deadzone() {
    // 16:9 remote stream displayed on a wide 2160x1080 (2:1) phone screen -> pillarboxed!
    // Content rect: width = 1080 * 16/9 = 1920, offset_x = (2160 - 1920)/2 = 120.
    let (nx0, ny0) = map_direct_touch(120.0, 0.0, 2160.0, 1080.0, 3840, 2160);
    let (nx_mid, ny_mid) = map_direct_touch(1080.0, 540.0, 2160.0, 1080.0, 3840, 2160);
    let (nx1, ny1) = map_direct_touch(2040.0, 1080.0, 2160.0, 1080.0, 3840, 2160);
    assert!((nx0 - 0.0).abs() < 1e-4 && (ny0 - 0.0).abs() < 1e-4);
    assert!((nx_mid - 0.5).abs() < 1e-4 && (ny_mid - 0.5).abs() < 1e-4);
    assert!((nx1 - 1.0).abs() < 1e-4 && (ny1 - 1.0).abs() < 1e-4);

    // Touch in left pillarbox clamps to 0.0 cleanly.
    let (nx_bar, _) = map_direct_touch(20.0, 540.0, 2160.0, 1080.0, 3840, 2160);
    assert_eq!(nx_bar, 0.0);

    // Gamepad deadzone suppresses tiny drift and preserves full deflection.
    let mut mapper = GamepadMapper::default();
    let drift = mapper.update(0, GamepadButtons::A, 0.04, -0.03, 0.0, 0.0, 0.01, 0.9);
    assert_eq!(drift.lx, 0.0);
    assert_eq!(drift.ly, 0.0);
    assert_eq!(drift.lt, 0.0);
    assert!(drift.rt > 0.85);
    assert_eq!(drift.gamepad_buttons, GamepadButtons::A);

    let full = mapper.update(0, GamepadButtons::START, 1.0, 0.0, -0.5, 0.5, 1.0, 0.0);
    assert!((full.lx - 1.0).abs() < 1e-4);
    assert!((full.lt - 1.0).abs() < 1e-4);
}

#[test]
fn cross_os_canonical_keymap_and_cmd_ctrl_smart_swap() {
    use vx_input::{translate_keyboard_event, KeyDomain, KeyModifiers, KeymapPolicy, OsKind};

    let swap_on = KeymapPolicy {
        auto_swap_cmd_ctrl: true,
    };
    let swap_off = KeymapPolicy {
        auto_swap_cmd_ctrl: false,
    };

    // macOS Cmd+C (CGKeyCode 0x08 + META) -> Windows Ctrl+C (VK_C 0x43 + CTRL)
    let mac_to_win = translate_keyboard_event(
        KeyDomain::MacOsCg,
        0x08,
        KeyModifiers::META,
        OsKind::MacOs,
        OsKind::Windows,
        swap_on,
    );
    assert_eq!(mac_to_win.target_code, 0x43);
    assert_eq!(mac_to_win.target_modifiers, KeyModifiers::CTRL);

    // Windows Ctrl+V (VK_V 0x56 + CTRL) -> macOS Cmd+V (CGKeyCode 0x09 + META)
    let win_to_mac = translate_keyboard_event(
        KeyDomain::WinVk,
        0x56,
        KeyModifiers::CTRL,
        OsKind::Windows,
        OsKind::MacOs,
        swap_on,
    );
    assert_eq!(win_to_mac.target_code, 0x09);
    assert_eq!(win_to_mac.target_modifiers, KeyModifiers::META);

    // Swap disabled preserves raw CTRL modifier on macOS host
    let no_swap = translate_keyboard_event(
        KeyDomain::WinVk,
        0x56,
        KeyModifiers::CTRL,
        OsKind::Windows,
        OsKind::MacOs,
        swap_off,
    );
    assert_eq!(no_swap.target_code, 0x09);
    assert_eq!(no_swap.target_modifiers, KeyModifiers::CTRL);

    // Android KEYCODE_A (29) -> macOS kVK_ANSI_A (0x00) & Windows VK_A (0x41)
    let and_mac = translate_keyboard_event(
        KeyDomain::Android,
        29,
        0,
        OsKind::Android,
        OsKind::MacOs,
        swap_on,
    );
    assert_eq!(and_mac.target_code, 0x00);
    let and_win = translate_keyboard_event(
        KeyDomain::Android,
        29,
        0,
        OsKind::Android,
        OsKind::Windows,
        swap_on,
    );
    assert_eq!(and_win.target_code, 0x41);

    // HarmonyOS KEYCODE_W (2039) & KEYCODE_SPACE (2050) -> macOS (0x0D, 0x31) & Windows (0x57, 0x20)
    let ohos_mac = translate_keyboard_event(
        KeyDomain::Ohos,
        2039,
        0,
        OsKind::HarmonyOs,
        OsKind::MacOs,
        swap_on,
    );
    assert_eq!(ohos_mac.target_code, 0x0D);
    let ohos_win = translate_keyboard_event(
        KeyDomain::Ohos,
        2050,
        0,
        OsKind::HarmonyOs,
        OsKind::Windows,
        swap_on,
    );
    assert_eq!(ohos_win.target_code, 0x20);
}

#[test]
fn custom_virtual_keymap_presets_crud_and_wasd_macro_dispatch() {
    use vx_input::{KeyModifiers, KeymapPolicy, OsKind, VirtualKeymapManager};

    let tmp = std::env::temp_dir().join(format!("vx_keymap_test_{}.json", std::process::id()));
    let _ = std::fs::remove_file(&tmp);

    let mut mgr = VirtualKeymapManager::load_or_default(Some(tmp.clone()));
    assert_eq!(mgr.list_profiles().len(), 4);
    assert!(mgr.set_active("fps_shooter").is_ok());

    // WASD stick push forward-right -> presses W & D, then release -> releases both cleanly!
    let press = mgr
        .trigger_widget(
            "fps_wasd",
            true,
            0.8,
            -0.8,
            OsKind::Windows,
            KeymapPolicy::default(),
        )
        .unwrap();
    assert_eq!(press.len(), 2);
    assert!(press.iter().any(|e| e.code == 0x57 && e.pressed)); // W
    assert!(press.iter().any(|e| e.code == 0x44 && e.pressed)); // D

    let release = mgr
        .trigger_widget(
            "fps_wasd",
            false,
            0.0,
            0.0,
            OsKind::Windows,
            KeymapPolicy::default(),
        )
        .unwrap();
    assert_eq!(release.len(), 2);
    assert!(release.iter().all(|e| !e.pressed));

    // Fire button emits LMB; Gyro toggle flips override
    let fire = mgr
        .trigger_widget(
            "fps_fire",
            true,
            0.0,
            0.0,
            OsKind::Windows,
            KeymapPolicy::default(),
        )
        .unwrap();
    assert_eq!(fire[0].kind, InputKind::MouseButton);
    assert_eq!(fire[0].code, MouseButtons::LEFT);
    assert!(!mgr.gyro_enabled_override);
    mgr.trigger_widget(
        "fps_gyro",
        true,
        0.0,
        0.0,
        OsKind::Windows,
        KeymapPolicy::default(),
    )
    .unwrap();
    assert!(mgr.gyro_enabled_override);

    // Office macro translates Ctrl+C -> Cmd+C on macOS host
    mgr.set_active("desktop_office").unwrap();
    let copy_evs = mgr
        .trigger_widget(
            "off_copy",
            true,
            0.0,
            0.0,
            OsKind::MacOs,
            KeymapPolicy::default(),
        )
        .unwrap();
    assert_eq!(copy_evs.len(), 2);
    assert_eq!(copy_evs[0].code, 0x08); // kVK_ANSI_C
    assert_eq!(copy_evs[0].modifiers, KeyModifiers::META);

    // Save custom profile, persist to disk, reload, then delete
    let custom_json = r#"{"id":"my_rpg","name":"My RPG","widgets":[{"id":"cast_1","label":"1","kind":"key","norm_x":0.5,"norm_y":0.5,"key_code":49}]}"#;
    assert_eq!(mgr.save_profile_json(custom_json).unwrap(), "my_rpg");
    mgr.set_active("my_rpg").unwrap();

    let reloaded = VirtualKeymapManager::load_or_default(Some(tmp.clone()));
    assert_eq!(reloaded.active_profile().unwrap().id, "my_rpg");

    mgr.delete_profile("my_rpg").unwrap();
    assert!(!mgr.list_profiles().iter().any(|p| p.id == "my_rpg"));
    let _ = std::fs::remove_file(&tmp);
}

#[test]
fn stylus_pen_pressure_tilt_and_gyro_aiming_deadzone() {
    use vx_input::{pen_event, GyroAimMode, GyroAimProcessor, PenFlags, PenPhase};

    let pen = pen_event(0.4, 0.6, 0.85, -15.0, 22.5, 90.0, 1, PenPhase::Move, true);
    assert_eq!(pen.kind, InputKind::Pen);
    assert!((pen.pressure - 0.85).abs() < 1e-4);
    assert!((pen.tilt_x + 15.0).abs() < 1e-4);
    assert!((pen.tilt_y - 22.5).abs() < 1e-4);
    assert_eq!(
        pen.tool_flags,
        PenFlags::ERASER | PenFlags::IN_CONTACT | PenFlags::BARREL
    );

    let mut gyro = GyroAimProcessor::default();
    // Noise below deadzone is filtered out in MouseRel mode
    assert!(gyro
        .feed(0.01, -0.01, 0.0, 0.008, GyroAimMode::MouseRel)
        .is_none());
    // Clear yaw turn produces relative mouse motion
    let aim = gyro
        .feed(0.1, -1.2, 0.0, 0.016, GyroAimMode::MouseRel)
        .expect("gyro above deadzone must emit PointerRel");
    assert_eq!(aim.kind, InputKind::PointerRel);
    assert!(aim.x > 1.0);

    // RightStick mode maps gyro rates to clamped analog stick
    let stick = gyro
        .feed(0.5, -1.5, 0.0, 0.016, GyroAimMode::RightStick)
        .expect("gyro stick must emit Gamepad");
    assert_eq!(stick.kind, InputKind::Gamepad);
    assert!(stick.rx > 0.2 && stick.rx <= 1.0);
}
