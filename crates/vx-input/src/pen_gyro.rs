use vx_protocol::{InputKind, InputPacket};

use crate::model::{gamepad_event, pointer_rel_event};

pub struct PenFlags;
impl PenFlags {
    pub const ERASER: u32 = 1 << 0;
    pub const IN_CONTACT: u32 = 1 << 1;
    pub const BARREL: u32 = 1 << 2;
}

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PenPhase {
    Hover = 0,
    Down = 1,
    Move = 2,
    Up = 3,
}

impl From<u32> for PenPhase {
    fn from(v: u32) -> Self {
        match v {
            1 => Self::Down,
            2 => Self::Move,
            3 => Self::Up,
            _ => Self::Hover,
        }
    }
}

/// Construct a normalized stylus / pen `InputPacket` carrying pressure, tilt, twist, and tool flags.
#[allow(clippy::too_many_arguments)]
pub fn pen_event(
    norm_x: f32,
    norm_y: f32,
    pressure: f32,
    tilt_x: f32,
    tilt_y: f32,
    twist: f32,
    buttons: u32,
    phase: PenPhase,
    is_eraser: bool,
) -> InputPacket {
    let in_contact = matches!(phase, PenPhase::Down | PenPhase::Move) && pressure > 0.0;
    let mut tool_flags = 0u32;
    if is_eraser {
        tool_flags |= PenFlags::ERASER;
    }
    if in_contact {
        tool_flags |= PenFlags::IN_CONTACT;
    }
    if buttons != 0 {
        tool_flags |= PenFlags::BARREL;
    }

    InputPacket {
        kind: InputKind::Pen,
        x: norm_x.clamp(0.0, 1.0),
        y: norm_y.clamp(0.0, 1.0),
        code: buttons,
        modifiers: phase as u32,
        pressed: in_contact,
        pressure: pressure.clamp(0.0, 1.0),
        tilt_x: tilt_x.clamp(-90.0, 90.0),
        tilt_y: tilt_y.clamp(-90.0, 90.0),
        twist: twist.rem_euclid(360.0),
        tool_flags,
        ..Default::default()
    }
}

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GyroAimMode {
    Off = 0,
    MouseRel = 1,
    RightStick = 2,
}

impl From<u32> for GyroAimMode {
    fn from(v: u32) -> Self {
        match v {
            1 => Self::MouseRel,
            2 => Self::RightStick,
            _ => Self::Off,
        }
    }
}

/// Low-latency mobile gyroscope aiming processor with radial deadzone and EWMA jitter filtering.
#[derive(Debug, Clone)]
pub struct GyroAimProcessor {
    pub deadzone_rad_s: f32,
    pub mouse_sensitivity: f32,
    pub stick_max_rad_s: f32,
    pub smoothing_alpha: f32,
    filt_pitch: f32,
    filt_yaw: f32,
}

impl Default for GyroAimProcessor {
    fn default() -> Self {
        Self {
            deadzone_rad_s: 0.025,
            mouse_sensitivity: 420.0,
            stick_max_rad_s: 2.5,
            smoothing_alpha: 0.65,
            filt_pitch: 0.0,
            filt_yaw: 0.0,
        }
    }
}

impl GyroAimProcessor {
    pub fn reset(&mut self) {
        self.filt_pitch = 0.0;
        self.filt_yaw = 0.0;
    }

    /// Feed raw mobile gyroscope angular rates (rad/s) and frame `dt_sec`.
    /// Returns an `InputPacket` (`PointerRel` or `Gamepad`) when outside the deadzone.
    pub fn feed(
        &mut self,
        pitch_rate: f32,
        yaw_rate: f32,
        _roll_rate: f32,
        dt_sec: f32,
        mode: GyroAimMode,
    ) -> Option<InputPacket> {
        if mode == GyroAimMode::Off || !pitch_rate.is_finite() || !yaw_rate.is_finite() {
            return None;
        }
        let dt = dt_sec.clamp(0.001, 0.050);

        // Apply low-pass smoothing to suppress MEMS gyro high-frequency noise.
        let a = self.smoothing_alpha.clamp(0.1, 1.0);
        self.filt_pitch = self.filt_pitch * (1.0 - a) + pitch_rate * a;
        self.filt_yaw = self.filt_yaw * (1.0 - a) + yaw_rate * a;

        let mag = self.filt_pitch.hypot(self.filt_yaw);
        if mag <= self.deadzone_rad_s {
            if mode == GyroAimMode::RightStick {
                return Some(gamepad_event(0, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0));
            }
            return None;
        }

        // Smooth radial deadzone subtraction
        let scale = (mag - self.deadzone_rad_s) / mag;
        let eff_yaw = self.filt_yaw * scale;
        let eff_pitch = self.filt_pitch * scale;

        match mode {
            GyroAimMode::Off => None,
            GyroAimMode::MouseRel => {
                // Turning phone right (negative yaw in standard RHS) moves crosshair right (+dx).
                let dx = -eff_yaw * dt * self.mouse_sensitivity;
                let dy = -eff_pitch * dt * self.mouse_sensitivity;
                if dx.abs() < 1e-3 && dy.abs() < 1e-3 {
                    None
                } else {
                    Some(pointer_rel_event(dx, dy))
                }
            }
            GyroAimMode::RightStick => {
                let rx = (-eff_yaw / self.stick_max_rad_s).clamp(-1.0, 1.0);
                let ry = (eff_pitch / self.stick_max_rad_s).clamp(-1.0, 1.0);
                Some(gamepad_event(0, 0, 0.0, 0.0, rx, ry, 0.0, 0.0))
            }
        }
    }
}
