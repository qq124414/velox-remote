use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use vx_protocol::InputPacket;

use crate::model::{
    mouse_button_event, mouse_wheel_event, pointer_abs_event, pointer_rel_event, MouseButtons,
};

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TouchMode {
    Trackpad = 0,
    Direct = 1,
}

impl From<u32> for TouchMode {
    fn from(v: u32) -> Self {
        match v {
            1 => Self::Direct,
            _ => Self::Trackpad,
        }
    }
}

#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TouchPhase {
    Down = 0,
    Move = 1,
    Up = 2,
    Cancel = 3,
}

impl From<i32> for TouchPhase {
    fn from(v: i32) -> Self {
        match v {
            0 => Self::Down,
            1 => Self::Move,
            2 => Self::Up,
            _ => Self::Cancel,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct TouchConfig {
    /// Base pointer sensitivity multiplier (default: 1.0).
    pub sensitivity: f32,
    /// Two-finger scroll speed multiplier (default: 1.0).
    pub scroll_speed: f32,
    /// Exponential inertia decay constant lambda in 1/seconds (default: 4.5).
    pub inertia_decay_rate: f32,
    /// Velocity floor below which inertia stops (scroll units / sec, default: 0.15).
    pub inertia_min_velocity: f32,
    /// Natural macOS/iOS scroll direction (default: true).
    pub natural_scroll: bool,
    /// Single-finger tap emits left click (default: true).
    pub tap_to_click: bool,
    /// Two-finger tap emits right click (default: true).
    pub two_finger_right_click: bool,
    /// Maximum tap duration in milliseconds (default: 220ms).
    pub tap_max_duration_ms: u64,
    /// Maximum pointer travel in logical pixels for tap recognition (default: 14px).
    pub tap_max_distance_px: f32,
    /// Window after a single tap to engage tap-and-a-half drag-lock (default: 320ms).
    pub double_tap_window_ms: u64,
    /// Long-press threshold in direct-touch mode for right click (default: 450ms).
    pub long_press_ms: u64,
}

impl Default for TouchConfig {
    fn default() -> Self {
        Self {
            sensitivity: 1.0,
            scroll_speed: 1.0,
            inertia_decay_rate: 4.5,
            inertia_min_velocity: 0.15,
            natural_scroll: true,
            tap_to_click: true,
            two_finger_right_click: true,
            tap_max_duration_ms: 220,
            tap_max_distance_px: 14.0,
            double_tap_window_ms: 320,
            long_press_ms: 450,
        }
    }
}

/// Apply a macOS-inspired non-linear velocity-based pointer acceleration curve.
/// Slow precision movement preserves fine control (~0.8x), while fast flicks scale up to ~2.8x.
pub fn apply_pointer_acceleration(dx: f32, dy: f32, dt_secs: f32, sensitivity: f32) -> (f32, f32) {
    let dist = dx.hypot(dy);
    if dist <= 1e-6 {
        return (0.0, 0.0);
    }
    let dt = dt_secs.clamp(0.002, 0.100);
    let speed_px_per_sec = dist / dt;

    // Smooth sigmoid-like gain curve between 0.80 (micro-aim) and 2.80 (rapid 4K sweep).
    let norm = (speed_px_per_sec / 700.0).clamp(0.0, 4.0);
    let curve = 0.80 + 2.00 * (norm.powf(1.35) / (1.0 + norm.powf(1.35)));
    let gain = curve * sensitivity.clamp(0.1, 5.0);

    (dx * gain, dy * gain)
}

/// Letterbox/pillarbox-aware coordinate mapping from local touch viewport to normalized [0, 1]
/// remote stream coordinates.
pub fn map_direct_touch(
    x: f32,
    y: f32,
    view_w: f32,
    view_h: f32,
    remote_w: u32,
    remote_h: u32,
) -> (f32, f32) {
    if view_w <= 1.0 || view_h <= 1.0 {
        return (0.0, 0.0);
    }
    let (content_x, content_y, content_w, content_h) = if remote_w > 0 && remote_h > 0 {
        let view_aspect = view_w / view_h;
        let remote_aspect = remote_w as f32 / remote_h as f32;
        if view_aspect > remote_aspect {
            // Pillarbox (bars left/right)
            let cw = view_h * remote_aspect;
            let cx = (view_w - cw) * 0.5;
            (cx, 0.0, cw, view_h)
        } else {
            // Letterbox (bars top/bottom)
            let ch = view_w / remote_aspect;
            let cy = (view_h - ch) * 0.5;
            (0.0, cy, view_w, ch)
        }
    } else {
        (0.0, 0.0, view_w, view_h)
    };

    let nx = ((x - content_x) / content_w.max(1.0)).clamp(0.0, 1.0);
    let ny = ((y - content_y) / content_h.max(1.0)).clamp(0.0, 1.0);
    (nx, ny)
}

#[derive(Debug, Clone, Copy)]
struct ActiveTouch {
    start_x: f32,
    start_y: f32,
    last_x: f32,
    last_y: f32,
    start_ms: u64,
    last_ms: u64,
    travel_px: f32,
}

/// Stateful multi-touch trackpad & direct-touch physics engine with exponential-decay scroll inertia.
#[derive(Debug, Clone)]
pub struct TouchPhysicsEngine {
    config: TouchConfig,
    active_mode: TouchMode,
    remote_width: u32,
    remote_height: u32,
    touches: BTreeMap<i32, ActiveTouch>,
    max_fingers_in_gesture: usize,
    gesture_start_ms: u64,
    max_gesture_travel_px: f32,
    last_single_tap_up_ms: Option<u64>,
    drag_lock_armed: bool,
    drag_lock_active: bool,
    last_two_finger_centroid: Option<(f32, f32, u64)>,
    scroll_vel_x: f32,
    scroll_vel_y: f32,
    inertia_active: bool,
    last_inertia_tick_ms: u64,
    direct_primary_pressed: bool,
    direct_long_press_triggered: bool,
}

impl Default for TouchPhysicsEngine {
    fn default() -> Self {
        Self::new(TouchConfig::default())
    }
}

impl TouchPhysicsEngine {
    pub fn new(config: TouchConfig) -> Self {
        Self {
            config,
            active_mode: TouchMode::Trackpad,
            remote_width: 0,
            remote_height: 0,
            touches: BTreeMap::new(),
            max_fingers_in_gesture: 0,
            gesture_start_ms: 0,
            max_gesture_travel_px: 0.0,
            last_single_tap_up_ms: None,
            drag_lock_armed: false,
            drag_lock_active: false,
            last_two_finger_centroid: None,
            scroll_vel_x: 0.0,
            scroll_vel_y: 0.0,
            inertia_active: false,
            last_inertia_tick_ms: 0,
            direct_primary_pressed: false,
            direct_long_press_triggered: false,
        }
    }

    pub fn config(&self) -> TouchConfig {
        self.config
    }

    pub fn set_config(&mut self, config: TouchConfig) {
        self.config = TouchConfig {
            sensitivity: config.sensitivity.clamp(0.1, 5.0),
            scroll_speed: config.scroll_speed.clamp(0.1, 5.0),
            inertia_decay_rate: config.inertia_decay_rate.clamp(0.5, 20.0),
            inertia_min_velocity: config.inertia_min_velocity.clamp(0.01, 2.0),
            ..config
        };
    }

    pub fn set_remote_dimensions(&mut self, width: u32, height: u32) {
        self.remote_width = width;
        self.remote_height = height;
    }

    pub fn is_inertia_active(&self) -> bool {
        self.inertia_active
    }

    pub fn is_drag_lock_active(&self) -> bool {
        self.drag_lock_active
    }

    pub fn inertia_velocity(&self) -> (f32, f32) {
        (self.scroll_vel_x, self.scroll_vel_y)
    }

    pub fn reset(&mut self) {
        self.touches.clear();
        self.max_fingers_in_gesture = 0;
        self.max_gesture_travel_px = 0.0;
        self.drag_lock_armed = false;
        self.drag_lock_active = false;
        self.last_two_finger_centroid = None;
        self.scroll_vel_x = 0.0;
        self.scroll_vel_y = 0.0;
        self.inertia_active = false;
        self.direct_primary_pressed = false;
        self.direct_long_press_triggered = false;
        self.active_mode = TouchMode::Trackpad;
    }

    /// Feed a raw platform multi-touch sample and get zero or more synthesized desktop input events.
    #[allow(clippy::too_many_arguments)]
    pub fn feed_touch(
        &mut self,
        mode: TouchMode,
        pointer_id: i32,
        phase: TouchPhase,
        x: f32,
        y: f32,
        view_w: f32,
        view_h: f32,
        timestamp_ms: u64,
    ) -> Vec<InputPacket> {
        self.active_mode = mode;
        match mode {
            TouchMode::Trackpad => self.feed_trackpad(pointer_id, phase, x, y, timestamp_ms),
            TouchMode::Direct => {
                self.feed_direct(pointer_id, phase, x, y, view_w, view_h, timestamp_ms)
            }
        }
    }

    /// Advance exponential-decay scroll inertia for a display-link / choreographer frame tick.
    pub fn tick_inertia(&mut self, timestamp_ms: u64) -> Vec<InputPacket> {
        let mut out = Vec::new();
        if self.active_mode == TouchMode::Direct
            && !self.direct_long_press_triggered
            && self.touches.len() == 1
        {
            let touch = self
                .touches
                .values()
                .next()
                .expect("one active direct touch");
            let held_ms = timestamp_ms.saturating_sub(touch.start_ms);
            if held_ms >= self.config.long_press_ms
                && touch.travel_px <= self.config.tap_max_distance_px
            {
                self.direct_long_press_triggered = true;
                if self.direct_primary_pressed {
                    out.push(mouse_button_event(MouseButtons::LEFT, false));
                    self.direct_primary_pressed = false;
                }
                out.push(mouse_button_event(MouseButtons::RIGHT, true));
                out.push(mouse_button_event(MouseButtons::RIGHT, false));
            }
        }
        if !self.inertia_active {
            return out;
        }
        if timestamp_ms <= self.last_inertia_tick_ms {
            return Vec::new();
        }

        let dt_ms = timestamp_ms - self.last_inertia_tick_ms;
        self.last_inertia_tick_ms = timestamp_ms;
        let dt = (dt_ms as f32 / 1000.0).min(0.10);
        let lambda = self.config.inertia_decay_rate.max(0.5);
        let decay = (-lambda * dt).exp();

        // Exact integral of v0 * exp(-lambda * t) over [0, dt].
        let integral_factor = (1.0 - decay) / lambda;
        let dx = self.scroll_vel_x * integral_factor;
        let dy = self.scroll_vel_y * integral_factor;

        self.scroll_vel_x *= decay;
        self.scroll_vel_y *= decay;

        let speed = self.scroll_vel_x.hypot(self.scroll_vel_y);
        if speed < self.config.inertia_min_velocity {
            self.inertia_active = false;
            self.scroll_vel_x = 0.0;
            self.scroll_vel_y = 0.0;
        }

        if dx.abs() > 1e-4 || dy.abs() > 1e-4 {
            out.push(mouse_wheel_event(dx, dy));
        }
        out
    }

    fn feed_trackpad(
        &mut self,
        pointer_id: i32,
        phase: TouchPhase,
        x: f32,
        y: f32,
        timestamp_ms: u64,
    ) -> Vec<InputPacket> {
        let mut out = Vec::new();

        match phase {
            TouchPhase::Down => {
                // Touching the glass immediately stops any coasting inertia.
                self.inertia_active = false;
                self.scroll_vel_x = 0.0;
                self.scroll_vel_y = 0.0;

                if self.touches.is_empty() {
                    self.gesture_start_ms = timestamp_ms;
                    self.max_fingers_in_gesture = 0;
                    self.max_gesture_travel_px = 0.0;
                    self.last_two_finger_centroid = None;

                    // Arm tap-and-a-half drag-lock when touching down quickly after a single tap.
                    if let Some(prev_tap_ms) = self.last_single_tap_up_ms {
                        if timestamp_ms.saturating_sub(prev_tap_ms)
                            <= self.config.double_tap_window_ms
                        {
                            self.drag_lock_armed = true;
                        } else {
                            self.drag_lock_armed = false;
                        }
                    }
                } else {
                    // Adding a second finger cancels drag-lock arming.
                    self.drag_lock_armed = false;
                }

                self.touches.insert(
                    pointer_id,
                    ActiveTouch {
                        start_x: x,
                        start_y: y,
                        last_x: x,
                        last_y: y,
                        start_ms: timestamp_ms,
                        last_ms: timestamp_ms,
                        travel_px: 0.0,
                    },
                );
                self.max_fingers_in_gesture = self.max_fingers_in_gesture.max(self.touches.len());

                if self.touches.len() == 2 {
                    let (cx, cy) = self.two_finger_centroid();
                    self.last_two_finger_centroid = Some((cx, cy, timestamp_ms));
                }
            }
            TouchPhase::Move => {
                let Some(touch) = self.touches.get_mut(&pointer_id) else {
                    return out;
                };
                let dx = x - touch.last_x;
                let dy = y - touch.last_y;
                let dt_ms = timestamp_ms.saturating_sub(touch.last_ms).max(1);
                touch.last_x = x;
                touch.last_y = y;
                touch.last_ms = timestamp_ms;
                touch.travel_px += dx.hypot(dy);
                let touch_travel = touch.travel_px;
                let total_from_start = (x - touch.start_x).hypot(y - touch.start_y);
                self.max_gesture_travel_px = self
                    .max_gesture_travel_px
                    .max(touch_travel)
                    .max(total_from_start);

                if self.touches.len() == 1 && self.max_fingers_in_gesture == 1 {
                    if self.drag_lock_armed && !self.drag_lock_active && touch_travel > 3.0 {
                        self.drag_lock_active = true;
                        self.drag_lock_armed = false;
                        out.push(mouse_button_event(MouseButtons::LEFT, true));
                    }
                    let (ax, ay) = apply_pointer_acceleration(
                        dx,
                        dy,
                        dt_ms as f32 / 1000.0,
                        self.config.sensitivity,
                    );
                    if ax.abs() > 1e-4 || ay.abs() > 1e-4 {
                        out.push(pointer_rel_event(ax, ay));
                    }
                } else if self.touches.len() == 2 {
                    let (cx, cy) = self.two_finger_centroid();
                    if let Some((prev_x, prev_y, prev_ms)) = self.last_two_finger_centroid {
                        let sdx = cx - prev_x;
                        let sdy = cy - prev_y;
                        let sdt = (timestamp_ms.saturating_sub(prev_ms).max(1) as f32) / 1000.0;
                        let dir = if self.config.natural_scroll {
                            1.0
                        } else {
                            -1.0
                        };
                        // Convert pixel delta into logical scroll units (~18px per notch).
                        let unit_scale = (self.config.scroll_speed / 18.0) * dir;
                        let wx = sdx * unit_scale;
                        let wy = sdy * unit_scale;
                        if wx.abs() > 1e-4 || wy.abs() > 1e-4 {
                            out.push(mouse_wheel_event(wx, wy));
                            let inst_vx = wx / sdt.max(0.004);
                            let inst_vy = wy / sdt.max(0.004);
                            // Exponentially smoothed velocity estimator to filter digitizer jitter.
                            self.scroll_vel_x = self.scroll_vel_x * 0.45 + inst_vx * 0.55;
                            self.scroll_vel_y = self.scroll_vel_y * 0.45 + inst_vy * 0.55;
                        }
                    }
                    self.last_two_finger_centroid = Some((cx, cy, timestamp_ms));
                }
            }
            TouchPhase::Up | TouchPhase::Cancel => {
                if let Some(touch) = self.touches.remove(&pointer_id) {
                    let final_dist = (x - touch.start_x).hypot(y - touch.start_y);
                    self.max_gesture_travel_px = self
                        .max_gesture_travel_px
                        .max(touch.travel_px)
                        .max(final_dist);
                }

                if self.touches.len() < 2 {
                    self.last_two_finger_centroid = None;
                }

                // When all fingers have lifted, finalize clicks, drag-lock, or scroll inertia.
                if self.touches.is_empty() {
                    if self.drag_lock_active {
                        self.drag_lock_active = false;
                        self.drag_lock_armed = false;
                        self.last_single_tap_up_ms = None;
                        out.push(mouse_button_event(MouseButtons::LEFT, false));
                    } else if phase == TouchPhase::Up {
                        let duration = timestamp_ms.saturating_sub(self.gesture_start_ms);
                        let is_tap = duration <= self.config.tap_max_duration_ms
                            && self.max_gesture_travel_px <= self.config.tap_max_distance_px;

                        if is_tap && self.max_fingers_in_gesture == 1 && self.config.tap_to_click {
                            out.push(mouse_button_event(MouseButtons::LEFT, true));
                            out.push(mouse_button_event(MouseButtons::LEFT, false));
                            self.last_single_tap_up_ms = Some(timestamp_ms);
                        } else if is_tap
                            && self.max_fingers_in_gesture == 2
                            && self.config.two_finger_right_click
                        {
                            out.push(mouse_button_event(MouseButtons::RIGHT, true));
                            out.push(mouse_button_event(MouseButtons::RIGHT, false));
                            self.last_single_tap_up_ms = None;
                        } else if self.max_fingers_in_gesture == 2 {
                            let speed = self.scroll_vel_x.hypot(self.scroll_vel_y);
                            if speed >= self.config.inertia_min_velocity {
                                self.inertia_active = true;
                                self.last_inertia_tick_ms = timestamp_ms;
                            } else {
                                self.scroll_vel_x = 0.0;
                                self.scroll_vel_y = 0.0;
                            }
                            self.last_single_tap_up_ms = None;
                        } else {
                            self.last_single_tap_up_ms = None;
                        }
                    }

                    self.drag_lock_armed = false;
                    self.max_fingers_in_gesture = 0;
                    self.max_gesture_travel_px = 0.0;
                }
            }
        }

        out
    }

    #[allow(clippy::too_many_arguments)]
    fn feed_direct(
        &mut self,
        pointer_id: i32,
        phase: TouchPhase,
        x: f32,
        y: f32,
        view_w: f32,
        view_h: f32,
        timestamp_ms: u64,
    ) -> Vec<InputPacket> {
        let mut out = Vec::new();

        match phase {
            TouchPhase::Down => {
                self.inertia_active = false;
                self.scroll_vel_x = 0.0;
                self.scroll_vel_y = 0.0;

                if self.touches.is_empty() {
                    self.gesture_start_ms = timestamp_ms;
                    self.max_fingers_in_gesture = 0;
                    self.max_gesture_travel_px = 0.0;
                    self.direct_long_press_triggered = false;
                }

                self.touches.insert(
                    pointer_id,
                    ActiveTouch {
                        start_x: x,
                        start_y: y,
                        last_x: x,
                        last_y: y,
                        start_ms: timestamp_ms,
                        last_ms: timestamp_ms,
                        travel_px: 0.0,
                    },
                );
                self.max_fingers_in_gesture = self.max_fingers_in_gesture.max(self.touches.len());

                if self.touches.len() == 1 {
                    let (nx, ny) = map_direct_touch(
                        x,
                        y,
                        view_w,
                        view_h,
                        self.remote_width,
                        self.remote_height,
                    );
                    out.push(pointer_abs_event(nx, ny));
                    out.push(mouse_button_event(MouseButtons::LEFT, true));
                    self.direct_primary_pressed = true;
                } else if self.touches.len() == 2 {
                    if self.direct_primary_pressed {
                        out.push(mouse_button_event(MouseButtons::LEFT, false));
                        self.direct_primary_pressed = false;
                    }
                    let (cx, cy) = self.two_finger_centroid();
                    self.last_two_finger_centroid = Some((cx, cy, timestamp_ms));
                }
            }
            TouchPhase::Move => {
                let Some(touch) = self.touches.get_mut(&pointer_id) else {
                    return out;
                };
                let dx = x - touch.last_x;
                let dy = y - touch.last_y;
                touch.last_x = x;
                touch.last_y = y;
                touch.last_ms = timestamp_ms;
                touch.travel_px += dx.hypot(dy);
                let hold_ms = timestamp_ms.saturating_sub(touch.start_ms);
                let travel = touch.travel_px;
                self.max_gesture_travel_px = self.max_gesture_travel_px.max(travel);

                if self.touches.len() == 1 && self.max_fingers_in_gesture == 1 {
                    let (nx, ny) = map_direct_touch(
                        x,
                        y,
                        view_w,
                        view_h,
                        self.remote_width,
                        self.remote_height,
                    );
                    out.push(pointer_abs_event(nx, ny));

                    if !self.direct_long_press_triggered
                        && hold_ms >= self.config.long_press_ms
                        && travel <= self.config.tap_max_distance_px
                    {
                        self.direct_long_press_triggered = true;
                        if self.direct_primary_pressed {
                            out.push(mouse_button_event(MouseButtons::LEFT, false));
                            self.direct_primary_pressed = false;
                        }
                        out.push(mouse_button_event(MouseButtons::RIGHT, true));
                        out.push(mouse_button_event(MouseButtons::RIGHT, false));
                    }
                } else if self.touches.len() == 2 {
                    let (cx, cy) = self.two_finger_centroid();
                    if let Some((prev_x, prev_y, prev_ms)) = self.last_two_finger_centroid {
                        let sdx = cx - prev_x;
                        let sdy = cy - prev_y;
                        let sdt = (timestamp_ms.saturating_sub(prev_ms).max(1) as f32) / 1000.0;
                        let dir = if self.config.natural_scroll {
                            1.0
                        } else {
                            -1.0
                        };
                        let unit_scale = (self.config.scroll_speed / 18.0) * dir;
                        let wx = sdx * unit_scale;
                        let wy = sdy * unit_scale;
                        if wx.abs() > 1e-4 || wy.abs() > 1e-4 {
                            out.push(mouse_wheel_event(wx, wy));
                            self.scroll_vel_x =
                                self.scroll_vel_x * 0.45 + (wx / sdt.max(0.004)) * 0.55;
                            self.scroll_vel_y =
                                self.scroll_vel_y * 0.45 + (wy / sdt.max(0.004)) * 0.55;
                        }
                    }
                    self.last_two_finger_centroid = Some((cx, cy, timestamp_ms));
                }
            }
            TouchPhase::Up | TouchPhase::Cancel => {
                self.touches.remove(&pointer_id);
                if self.touches.len() < 2 {
                    self.last_two_finger_centroid = None;
                }
                if self.touches.is_empty() {
                    if self.direct_primary_pressed {
                        let (nx, ny) = map_direct_touch(
                            x,
                            y,
                            view_w,
                            view_h,
                            self.remote_width,
                            self.remote_height,
                        );
                        out.push(pointer_abs_event(nx, ny));
                        out.push(mouse_button_event(MouseButtons::LEFT, false));
                        self.direct_primary_pressed = false;
                    } else if phase == TouchPhase::Up && self.max_fingers_in_gesture == 2 {
                        let speed = self.scroll_vel_x.hypot(self.scroll_vel_y);
                        if speed >= self.config.inertia_min_velocity {
                            self.inertia_active = true;
                            self.last_inertia_tick_ms = timestamp_ms;
                        }
                    }
                    self.max_fingers_in_gesture = 0;
                    self.max_gesture_travel_px = 0.0;
                    self.direct_long_press_triggered = false;
                }
            }
        }

        out
    }

    fn two_finger_centroid(&self) -> (f32, f32) {
        let mut sx = 0.0f32;
        let mut sy = 0.0f32;
        let mut n = 0.0f32;
        for t in self.touches.values().take(2) {
            sx += t.last_x;
            sy += t.last_y;
            n += 1.0;
        }
        if n > 0.0 {
            (sx / n, sy / n)
        } else {
            (0.0, 0.0)
        }
    }
}
