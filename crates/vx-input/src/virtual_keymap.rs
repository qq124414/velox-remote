use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};
use vx_protocol::InputPacket;

use crate::keymap::{translate_keyboard_event, KeyDomain, KeymapPolicy, OsKind};
use crate::model::{
    gamepad_event, keyboard_event, mouse_button_event, mouse_wheel_event, KeyModifiers,
    MouseButtons,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WidgetKind {
    Key,
    MouseBtn,
    Wheel,
    Stick,
    Macro,
    GyroToggle,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroStep {
    pub key_code: u32,
    #[serde(default)]
    pub modifiers: u32,
    #[serde(default)]
    pub delay_ms: u32,
    #[serde(default)]
    pub is_mouse: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeymapWidget {
    pub id: String,
    pub label: String,
    pub kind: WidgetKind,
    pub norm_x: f32,
    pub norm_y: f32,
    #[serde(default = "default_scale")]
    pub size_scale: f32,
    #[serde(default = "default_opacity")]
    pub opacity: f32,
    /// Canonical Win32 VK keycode (or MouseButtons bitmask for MouseBtn, or scroll delta sign for Wheel).
    #[serde(default)]
    pub key_code: u32,
    #[serde(default)]
    pub modifiers: u32,
    #[serde(default)]
    pub macro_steps: Vec<MacroStep>,
}

fn default_scale() -> f32 {
    1.0
}

fn default_opacity() -> f32 {
    0.72
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeymapProfile {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub builtin: bool,
    #[serde(default)]
    pub description: String,
    pub widgets: Vec<KeymapWidget>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PersistedKeymaps {
    active_profile_id: String,
    profiles: Vec<KeymapProfile>,
}

/// Shared custom virtual keymap & game cloud preset engine (reused by HarmonyOS & Android).
pub struct VirtualKeymapManager {
    profiles: Vec<KeymapProfile>,
    active_profile_id: String,
    storage_path: Option<PathBuf>,
    /// Tracks pressed WASD state per stick widget id so direction switches never leave stuck keys.
    wasd_state: HashMap<String, [bool; 4]>,
    pub gyro_enabled_override: bool,
}

impl Default for VirtualKeymapManager {
    fn default() -> Self {
        Self::load_or_default(None)
    }
}

impl VirtualKeymapManager {
    pub fn load_or_default(storage_path: Option<PathBuf>) -> Self {
        let builtins = builtin_profiles();
        if let Some(ref path) = storage_path {
            if let Ok(raw) = fs::read_to_string(path) {
                if let Ok(mut persisted) = serde_json::from_str::<PersistedKeymaps>(&raw) {
                    // Ensure all built-ins exist even after upgrades.
                    for b in &builtins {
                        if !persisted.profiles.iter().any(|p| p.id == b.id) {
                            persisted.profiles.push(b.clone());
                        }
                    }
                    let active = if persisted
                        .profiles
                        .iter()
                        .any(|p| p.id == persisted.active_profile_id)
                    {
                        persisted.active_profile_id
                    } else {
                        "fps_shooter".to_string()
                    };
                    return Self {
                        profiles: persisted.profiles,
                        active_profile_id: active,
                        storage_path,
                        wasd_state: HashMap::new(),
                        gyro_enabled_override: false,
                    };
                }
            }
        }

        Self {
            profiles: builtins,
            active_profile_id: "xbox_standard".to_string(),
            storage_path,
            wasd_state: HashMap::new(),
            gyro_enabled_override: false,
        }
    }

    pub fn list_profiles(&self) -> &[KeymapProfile] {
        &self.profiles
    }

    pub fn list_profiles_json(&self) -> String {
        serde_json::to_string(&self.profiles).unwrap_or_else(|_| "[]".to_string())
    }

    pub fn active_profile(&self) -> Option<&KeymapProfile> {
        self.profiles
            .iter()
            .find(|p| p.id == self.active_profile_id)
    }

    pub fn active_profile_json(&self) -> String {
        self.active_profile()
            .and_then(|p| serde_json::to_string(p).ok())
            .unwrap_or_else(|| "{}".to_string())
    }

    pub fn set_active(&mut self, profile_id: &str) -> Result<(), &'static str> {
        if !self.profiles.iter().any(|p| p.id == profile_id) {
            return Err("keymap profile not found");
        }
        self.active_profile_id = profile_id.to_string();
        self.wasd_state.clear();
        let _ = self.persist();
        Ok(())
    }

    pub fn save_profile_json(&mut self, json: &str) -> Result<String, String> {
        let mut profile: KeymapProfile =
            serde_json::from_str(json).map_err(|e| format!("invalid profile json: {e}"))?;
        if profile.id.trim().is_empty() || profile.name.trim().is_empty() {
            return Err("profile id and name must be non-empty".into());
        }
        for w in &mut profile.widgets {
            w.norm_x = w.norm_x.clamp(0.0, 1.0);
            w.norm_y = w.norm_y.clamp(0.0, 1.0);
            w.size_scale = w.size_scale.clamp(0.5, 2.5);
            w.opacity = w.opacity.clamp(0.15, 1.0);
        }
        let id = profile.id.clone();
        if let Some(existing) = self.profiles.iter_mut().find(|p| p.id == id) {
            profile.builtin = existing.builtin;
            *existing = profile;
        } else {
            profile.builtin = false;
            self.profiles.push(profile);
        }
        let _ = self.persist();
        Ok(id)
    }

    pub fn delete_profile(&mut self, profile_id: &str) -> Result<(), &'static str> {
        let Some(pos) = self.profiles.iter().position(|p| p.id == profile_id) else {
            return Err("keymap profile not found");
        };
        if self.profiles[pos].builtin {
            // Reset built-in preset back to factory defaults cleanly.
            if let Some(factory) = builtin_profiles().into_iter().find(|p| p.id == profile_id) {
                self.profiles[pos] = factory;
            }
        } else {
            self.profiles.remove(pos);
            if self.active_profile_id == profile_id {
                self.active_profile_id = "xbox_standard".to_string();
            }
        }
        let _ = self.persist();
        Ok(())
    }

    /// Translate a virtual widget press/release/axis movement into concrete remote input events.
    pub fn trigger_widget(
        &mut self,
        widget_id: &str,
        pressed: bool,
        axis_x: f32,
        axis_y: f32,
        host_os: OsKind,
        policy: KeymapPolicy,
    ) -> Result<Vec<InputPacket>, &'static str> {
        let widget = self
            .active_profile()
            .and_then(|p| p.widgets.iter().find(|w| w.id == widget_id))
            .cloned()
            .ok_or("widget not found in active keymap profile")?;

        let mut events = Vec::new();
        let client_os = OsKind::current();

        match widget.kind {
            WidgetKind::Key => {
                let tr = translate_keyboard_event(
                    KeyDomain::WinVk,
                    widget.key_code,
                    widget.modifiers,
                    client_os,
                    host_os,
                    policy,
                );
                events.push(keyboard_event(tr.target_code, tr.target_modifiers, pressed));
            }
            WidgetKind::MouseBtn => {
                let mask = if widget.key_code == 0 {
                    MouseButtons::LEFT
                } else {
                    widget.key_code
                };
                events.push(mouse_button_event(mask, pressed));
            }
            WidgetKind::Wheel => {
                if pressed {
                    let delta = if widget.key_code == 0 {
                        axis_y
                    } else if widget.key_code == 1 {
                        1.0
                    } else {
                        -1.0
                    };
                    events.push(mouse_wheel_event(0.0, delta));
                }
            }
            WidgetKind::Stick => {
                if widget.id.contains("wasd") || widget.key_code == 1 {
                    // WASD virtual movement stick with 0.25 deadzone and stateful edge transitions.
                    let desired = if pressed {
                        [
                            axis_y < -0.25, // W (up)
                            axis_x < -0.25, // A (left)
                            axis_y > 0.25,  // S (down)
                            axis_x > 0.25,  // D (right)
                        ]
                    } else {
                        [false; 4]
                    };
                    const WASD_VKS: [u32; 4] = [0x57, 0x41, 0x53, 0x44]; // W, A, S, D
                    let prev = *self.wasd_state.get(&widget.id).unwrap_or(&[false; 4]);
                    for i in 0..4 {
                        if desired[i] != prev[i] {
                            let tr = translate_keyboard_event(
                                KeyDomain::WinVk,
                                WASD_VKS[i],
                                0,
                                client_os,
                                host_os,
                                policy,
                            );
                            events.push(keyboard_event(
                                tr.target_code,
                                tr.target_modifiers,
                                desired[i],
                            ));
                        }
                    }
                    self.wasd_state.insert(widget.id.clone(), desired);
                } else {
                    // Gamepad analog stick (left or right)
                    let (lx, ly, rx, ry) = if widget.id.contains("right") {
                        (0.0, 0.0, axis_x.clamp(-1.0, 1.0), axis_y.clamp(-1.0, 1.0))
                    } else {
                        (axis_x.clamp(-1.0, 1.0), axis_y.clamp(-1.0, 1.0), 0.0, 0.0)
                    };
                    events.push(gamepad_event(0, 0, lx, ly, rx, ry, 0.0, 0.0));
                }
            }
            WidgetKind::Macro => {
                if pressed {
                    for step in &widget.macro_steps {
                        if step.is_mouse {
                            events.push(mouse_button_event(step.key_code, true));
                            events.push(mouse_button_event(step.key_code, false));
                        } else {
                            let tr = translate_keyboard_event(
                                KeyDomain::WinVk,
                                step.key_code,
                                step.modifiers,
                                client_os,
                                host_os,
                                policy,
                            );
                            events.push(keyboard_event(tr.target_code, tr.target_modifiers, true));
                            events.push(keyboard_event(tr.target_code, tr.target_modifiers, false));
                        }
                    }
                }
            }
            WidgetKind::GyroToggle => {
                if pressed {
                    self.gyro_enabled_override = !self.gyro_enabled_override;
                }
            }
        }

        Ok(events)
    }

    fn persist(&self) -> std::io::Result<()> {
        let Some(ref path) = self.storage_path else {
            return Ok(());
        };
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let data = PersistedKeymaps {
            active_profile_id: self.active_profile_id.clone(),
            profiles: self.profiles.clone(),
        };
        let json = serde_json::to_string_pretty(&data)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
        let tmp = path.with_extension("json.tmp");
        fs::write(&tmp, json.as_bytes())?;
        fs::rename(&tmp, path)?;
        Ok(())
    }
}

fn key_widget(id: &str, label: &str, x: f32, y: f32, vk: u32, mods: u32) -> KeymapWidget {
    KeymapWidget {
        id: id.into(),
        label: label.into(),
        kind: WidgetKind::Key,
        norm_x: x,
        norm_y: y,
        size_scale: 1.0,
        opacity: 0.72,
        key_code: vk,
        modifiers: mods,
        macro_steps: Vec::new(),
    }
}

fn mouse_widget(id: &str, label: &str, x: f32, y: f32, btn: u32, scale: f32) -> KeymapWidget {
    KeymapWidget {
        id: id.into(),
        label: label.into(),
        kind: WidgetKind::MouseBtn,
        norm_x: x,
        norm_y: y,
        size_scale: scale,
        opacity: 0.75,
        key_code: btn,
        modifiers: 0,
        macro_steps: Vec::new(),
    }
}

pub fn builtin_profiles() -> Vec<KeymapProfile> {
    vec![
        KeymapProfile {
            id: "xbox_standard".into(),
            name: "Standard Gamepad".into(),
            builtin: true,
            description: "Xbox-layout dual-stick controller overlay".into(),
            widgets: vec![
                KeymapWidget {
                    id: "pad_left_stick".into(),
                    label: "LS".into(),
                    kind: WidgetKind::Stick,
                    norm_x: 0.16,
                    norm_y: 0.72,
                    size_scale: 1.4,
                    opacity: 0.68,
                    key_code: 0,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
                KeymapWidget {
                    id: "pad_right_stick".into(),
                    label: "RS".into(),
                    kind: WidgetKind::Stick,
                    norm_x: 0.74,
                    norm_y: 0.76,
                    size_scale: 1.3,
                    opacity: 0.68,
                    key_code: 0,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
                key_widget("pad_a", "A", 0.88, 0.72, 0x20, 0),
                key_widget("pad_b", "B", 0.94, 0.60, 0x1B, 0),
                key_widget("pad_x", "X", 0.82, 0.60, 0x52, 0),
                key_widget("pad_y", "Y", 0.88, 0.48, 0x45, 0),
            ],
        },
        KeymapProfile {
            id: "fps_shooter".into(),
            name: "FPS Shooter".into(),
            builtin: true,
            description: "WASD stick, Fire/ADS, Jump, Crouch, Reload, Wheel, and Gyro toggle"
                .into(),
            widgets: vec![
                KeymapWidget {
                    id: "fps_wasd".into(),
                    label: "WASD".into(),
                    kind: WidgetKind::Stick,
                    norm_x: 0.16,
                    norm_y: 0.72,
                    size_scale: 1.5,
                    opacity: 0.68,
                    key_code: 1,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
                mouse_widget("fps_fire", "Fire", 0.86, 0.72, MouseButtons::LEFT, 1.35),
                mouse_widget("fps_ads", "ADS", 0.88, 0.46, MouseButtons::RIGHT, 1.15),
                key_widget("fps_jump", "Jump", 0.76, 0.82, 0x20, 0),
                key_widget("fps_crouch", "Crouch", 0.70, 0.68, 0xA2, 0),
                key_widget("fps_reload", "R", 0.78, 0.56, 0x52, 0),
                key_widget("fps_interact", "F", 0.66, 0.52, 0x46, 0),
                KeymapWidget {
                    id: "fps_wheel_next".into(),
                    label: "Wpn+".into(),
                    kind: WidgetKind::Wheel,
                    norm_x: 0.92,
                    norm_y: 0.28,
                    size_scale: 0.9,
                    opacity: 0.65,
                    key_code: 1,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
                KeymapWidget {
                    id: "fps_wheel_prev".into(),
                    label: "Wpn-".into(),
                    kind: WidgetKind::Wheel,
                    norm_x: 0.84,
                    norm_y: 0.28,
                    size_scale: 0.9,
                    opacity: 0.65,
                    key_code: 2,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
                KeymapWidget {
                    id: "fps_gyro".into(),
                    label: "Gyro".into(),
                    kind: WidgetKind::GyroToggle,
                    norm_x: 0.12,
                    norm_y: 0.30,
                    size_scale: 0.95,
                    opacity: 0.70,
                    key_code: 0,
                    modifiers: 0,
                    macro_steps: Vec::new(),
                },
            ],
        },
        KeymapProfile {
            id: "moba_arpg".into(),
            name: "MOBA / ARPG".into(),
            builtin: true,
            description: "Q/W/E/R/D/F skill wheel + RMB move + Space center".into(),
            widgets: vec![
                key_widget("moba_q", "Q", 0.68, 0.78, 0x51, 0),
                key_widget("moba_w", "W", 0.74, 0.62, 0x57, 0),
                key_widget("moba_e", "E", 0.84, 0.54, 0x45, 0),
                key_widget("moba_r", "R", 0.92, 0.42, 0x52, 0),
                key_widget("moba_d", "D", 0.60, 0.84, 0x44, 0),
                key_widget("moba_f", "F", 0.60, 0.68, 0x46, 0),
                mouse_widget("moba_rmb", "Move", 0.86, 0.78, MouseButtons::RIGHT, 1.3),
                key_widget("moba_space", "Center", 0.14, 0.80, 0x20, 0),
                key_widget("moba_b", "Recall", 0.24, 0.82, 0x42, 0),
            ],
        },
        KeymapProfile {
            id: "desktop_office".into(),
            name: "Desktop / Office".into(),
            builtin: true,
            description: "Esc, Tab, Win/Cmd, Copy/Paste macros, LMB/RMB/MMB".into(),
            widgets: vec![
                key_widget("off_esc", "Esc", 0.08, 0.22, 0x1B, 0),
                key_widget("off_tab", "Tab", 0.08, 0.36, 0x09, 0),
                key_widget("off_meta", "Win", 0.08, 0.50, 0x5B, KeyModifiers::META),
                KeymapWidget {
                    id: "off_copy".into(),
                    label: "Copy".into(),
                    kind: WidgetKind::Macro,
                    norm_x: 0.16,
                    norm_y: 0.82,
                    size_scale: 1.0,
                    opacity: 0.72,
                    key_code: 0,
                    modifiers: 0,
                    macro_steps: vec![MacroStep {
                        key_code: 0x43,
                        modifiers: KeyModifiers::CTRL,
                        delay_ms: 0,
                        is_mouse: false,
                    }],
                },
                KeymapWidget {
                    id: "off_paste".into(),
                    label: "Paste".into(),
                    kind: WidgetKind::Macro,
                    norm_x: 0.26,
                    norm_y: 0.82,
                    size_scale: 1.0,
                    opacity: 0.72,
                    key_code: 0,
                    modifiers: 0,
                    macro_steps: vec![MacroStep {
                        key_code: 0x56,
                        modifiers: KeyModifiers::CTRL,
                        delay_ms: 0,
                        is_mouse: false,
                    }],
                },
                mouse_widget("off_lmb", "LMB", 0.74, 0.82, MouseButtons::LEFT, 1.0),
                mouse_widget("off_rmb", "RMB", 0.84, 0.82, MouseButtons::RIGHT, 1.0),
                mouse_widget("off_mmb", "MMB", 0.92, 0.82, MouseButtons::MIDDLE, 0.9),
            ],
        },
    ]
}
