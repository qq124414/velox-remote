use vx_protocol::{InputKind, InputPacket};

pub struct MouseButtons;
impl MouseButtons {
    pub const LEFT: u32 = 1 << 0;
    pub const RIGHT: u32 = 1 << 1;
    pub const MIDDLE: u32 = 1 << 2;
    pub const X1: u32 = 1 << 3;
    pub const X2: u32 = 1 << 4;
}

pub struct KeyModifiers;
impl KeyModifiers {
    pub const SHIFT: u32 = 1 << 0;
    pub const CTRL: u32 = 1 << 1;
    pub const ALT: u32 = 1 << 2;
    pub const META: u32 = 1 << 3;
}

pub struct GamepadButtons;
impl GamepadButtons {
    pub const DPAD_UP: u32 = 1 << 0;
    pub const DPAD_DOWN: u32 = 1 << 1;
    pub const DPAD_LEFT: u32 = 1 << 2;
    pub const DPAD_RIGHT: u32 = 1 << 3;
    pub const START: u32 = 1 << 4;
    pub const BACK: u32 = 1 << 5;
    pub const LEFT_THUMB: u32 = 1 << 6;
    pub const RIGHT_THUMB: u32 = 1 << 7;
    pub const LEFT_SHOULDER: u32 = 1 << 8;
    pub const RIGHT_SHOULDER: u32 = 1 << 9;
    pub const GUIDE: u32 = 1 << 10;
    pub const A: u32 = 1 << 12;
    pub const B: u32 = 1 << 13;
    pub const X: u32 = 1 << 14;
    pub const Y: u32 = 1 << 15;
}

pub fn pointer_abs_event(norm_x: f32, norm_y: f32) -> InputPacket {
    InputPacket {
        kind: InputKind::PointerAbs,
        x: norm_x.clamp(0.0, 1.0),
        y: norm_y.clamp(0.0, 1.0),
        ..Default::default()
    }
}

pub fn pointer_rel_event(dx: f32, dy: f32) -> InputPacket {
    InputPacket {
        kind: InputKind::PointerRel,
        x: dx,
        y: dy,
        ..Default::default()
    }
}

pub fn mouse_button_event(button_mask: u32, pressed: bool) -> InputPacket {
    InputPacket {
        kind: InputKind::MouseButton,
        code: button_mask,
        pressed,
        ..Default::default()
    }
}

pub fn mouse_wheel_event(dx: f32, dy: f32) -> InputPacket {
    InputPacket {
        kind: InputKind::MouseWheel,
        x: dx,
        y: dy,
        ..Default::default()
    }
}

pub fn keyboard_event(key_code: u32, modifiers: u32, pressed: bool) -> InputPacket {
    InputPacket {
        kind: InputKind::Keyboard,
        code: key_code,
        modifiers,
        pressed,
        ..Default::default()
    }
}

#[allow(clippy::too_many_arguments)]
pub fn gamepad_event(
    gamepad_id: u8,
    buttons: u32,
    lx: f32,
    ly: f32,
    rx: f32,
    ry: f32,
    lt: f32,
    rt: f32,
) -> InputPacket {
    InputPacket {
        kind: InputKind::Gamepad,
        gamepad_id,
        gamepad_buttons: buttons,
        lx: lx.clamp(-1.0, 1.0),
        ly: ly.clamp(-1.0, 1.0),
        rx: rx.clamp(-1.0, 1.0),
        ry: ry.clamp(-1.0, 1.0),
        lt: lt.clamp(0.0, 1.0),
        rt: rt.clamp(0.0, 1.0),
        ..Default::default()
    }
}

/// Expand an atomic shortcut combination (e.g. Ctrl+Alt+Del, Cmd+Tab) into press/release packets.
pub fn combo_keys(key_codes: &[u32], modifiers: u32) -> Vec<InputPacket> {
    let mut events = Vec::with_capacity(key_codes.len() * 2);
    for &code in key_codes {
        events.push(keyboard_event(code, modifiers, true));
    }
    for &code in key_codes.iter().rev() {
        events.push(keyboard_event(code, modifiers, false));
    }
    events
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
struct PadSlot {
    buttons: u32,
    lx: f32,
    ly: f32,
    rx: f32,
    ry: f32,
    lt: f32,
    rt: f32,
}

/// Virtual gamepad state normalizer with radial stick deadzone compensation (up to 4 pads).
#[derive(Debug, Clone)]
pub struct GamepadMapper {
    stick_deadzone: f32,
    trigger_deadzone: f32,
    slots: [PadSlot; 4],
}

impl Default for GamepadMapper {
    fn default() -> Self {
        Self::new(0.08, 0.03)
    }
}

impl GamepadMapper {
    pub fn new(stick_deadzone: f32, trigger_deadzone: f32) -> Self {
        Self {
            stick_deadzone: stick_deadzone.clamp(0.0, 0.45),
            trigger_deadzone: trigger_deadzone.clamp(0.0, 0.30),
            slots: [PadSlot::default(); 4],
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update(
        &mut self,
        pad_id: u8,
        buttons: u32,
        lx: f32,
        ly: f32,
        rx: f32,
        ry: f32,
        lt: f32,
        rt: f32,
    ) -> InputPacket {
        let (nlx, nly) = apply_radial_deadzone(lx, ly, self.stick_deadzone);
        let (nrx, nry) = apply_radial_deadzone(rx, ry, self.stick_deadzone);
        let nlt = apply_trigger_deadzone(lt, self.trigger_deadzone);
        let nrt = apply_trigger_deadzone(rt, self.trigger_deadzone);

        let idx = (pad_id as usize).min(3);
        self.slots[idx] = PadSlot {
            buttons,
            lx: nlx,
            ly: nly,
            rx: nrx,
            ry: nry,
            lt: nlt,
            rt: nrt,
        };

        gamepad_event(pad_id.min(3), buttons, nlx, nly, nrx, nry, nlt, nrt)
    }
}

fn apply_radial_deadzone(x: f32, y: f32, dz: f32) -> (f32, f32) {
    let cx = x.clamp(-1.0, 1.0);
    let cy = y.clamp(-1.0, 1.0);
    let mag = cx.hypot(cy);
    if mag <= dz || mag <= 1e-6 {
        return (0.0, 0.0);
    }
    let scaled = ((mag - dz) / (1.0 - dz)).min(1.0);
    let factor = scaled / mag;
    (
        (cx * factor).clamp(-1.0, 1.0),
        (cy * factor).clamp(-1.0, 1.0),
    )
}

fn apply_trigger_deadzone(val: f32, dz: f32) -> f32 {
    let c = val.clamp(0.0, 1.0);
    if c <= dz {
        0.0
    } else {
        ((c - dz) / (1.0 - dz)).clamp(0.0, 1.0)
    }
}
