use serde::{Deserialize, Serialize};

use crate::model::KeyModifiers;

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum KeyDomain {
    Hid = 0,
    WinVk = 1,
    MacOsCg = 2,
    Android = 3,
    Ohos = 4,
}

impl From<u32> for KeyDomain {
    fn from(v: u32) -> Self {
        match v {
            1 => Self::WinVk,
            2 => Self::MacOsCg,
            3 => Self::Android,
            4 => Self::Ohos,
            _ => Self::Hid,
        }
    }
}

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum OsKind {
    Unknown = 0,
    MacOs = 1,
    Windows = 2,
    Android = 3,
    HarmonyOs = 4,
    Linux = 5,
}

impl From<u32> for OsKind {
    fn from(v: u32) -> Self {
        match v {
            1 => Self::MacOs,
            2 => Self::Windows,
            3 => Self::Android,
            4 => Self::HarmonyOs,
            5 => Self::Linux,
            _ => Self::Unknown,
        }
    }
}

impl OsKind {
    pub fn from_tag(tag: &str) -> Self {
        match tag.to_ascii_lowercase().as_str() {
            "macos" | "darwin" | "osx" => Self::MacOs,
            "windows" | "win" | "win32" | "win64" => Self::Windows,
            "android" => Self::Android,
            "ohos" | "harmonyos" | "harmony" => Self::HarmonyOs,
            "linux" => Self::Linux,
            _ => Self::Unknown,
        }
    }

    pub fn current() -> Self {
        if cfg!(target_os = "macos") {
            Self::MacOs
        } else if cfg!(target_os = "windows") {
            Self::Windows
        } else if cfg!(target_os = "android") {
            Self::Android
        } else if cfg!(target_os = "linux") {
            Self::Linux
        } else {
            Self::HarmonyOs
        }
    }

    pub fn native_key_domain(self) -> KeyDomain {
        match self {
            Self::MacOs => KeyDomain::MacOsCg,
            Self::Windows => KeyDomain::WinVk,
            Self::Android => KeyDomain::Android,
            Self::HarmonyOs => KeyDomain::Ohos,
            Self::Linux | Self::Unknown => KeyDomain::WinVk,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeymapPolicy {
    pub auto_swap_cmd_ctrl: bool,
}

impl Default for KeymapPolicy {
    fn default() -> Self {
        Self {
            auto_swap_cmd_ctrl: true,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TranslatedKey {
    pub hid_usage: u32,
    pub target_code: u32,
    pub target_modifiers: u32,
}

#[derive(Debug, Clone, Copy)]
struct KeyEntry {
    hid: u32,
    win_vk: u32,
    macos_cg: u32,
    android: u32,
    ohos: u32,
}

const NO_KEY: u32 = 0xFFFF_FFFF;

// Canonical cross-OS keycode matrix anchored on USB HID Usage Page 0x07.
const KEY_TABLE: &[KeyEntry] = &[
    // Letters A-Z
    KeyEntry {
        hid: 0x04,
        win_vk: 0x41,
        macos_cg: 0x00,
        android: 29,
        ohos: 2017,
    }, // A
    KeyEntry {
        hid: 0x05,
        win_vk: 0x42,
        macos_cg: 0x0B,
        android: 30,
        ohos: 2018,
    }, // B
    KeyEntry {
        hid: 0x06,
        win_vk: 0x43,
        macos_cg: 0x08,
        android: 31,
        ohos: 2019,
    }, // C
    KeyEntry {
        hid: 0x07,
        win_vk: 0x44,
        macos_cg: 0x02,
        android: 32,
        ohos: 2020,
    }, // D
    KeyEntry {
        hid: 0x08,
        win_vk: 0x45,
        macos_cg: 0x0E,
        android: 33,
        ohos: 2021,
    }, // E
    KeyEntry {
        hid: 0x09,
        win_vk: 0x46,
        macos_cg: 0x03,
        android: 34,
        ohos: 2022,
    }, // F
    KeyEntry {
        hid: 0x0A,
        win_vk: 0x47,
        macos_cg: 0x05,
        android: 35,
        ohos: 2023,
    }, // G
    KeyEntry {
        hid: 0x0B,
        win_vk: 0x48,
        macos_cg: 0x04,
        android: 36,
        ohos: 2024,
    }, // H
    KeyEntry {
        hid: 0x0C,
        win_vk: 0x49,
        macos_cg: 0x22,
        android: 37,
        ohos: 2025,
    }, // I
    KeyEntry {
        hid: 0x0D,
        win_vk: 0x4A,
        macos_cg: 0x26,
        android: 38,
        ohos: 2026,
    }, // J
    KeyEntry {
        hid: 0x0E,
        win_vk: 0x4B,
        macos_cg: 0x28,
        android: 39,
        ohos: 2027,
    }, // K
    KeyEntry {
        hid: 0x0F,
        win_vk: 0x4C,
        macos_cg: 0x25,
        android: 40,
        ohos: 2028,
    }, // L
    KeyEntry {
        hid: 0x10,
        win_vk: 0x4D,
        macos_cg: 0x2E,
        android: 41,
        ohos: 2029,
    }, // M
    KeyEntry {
        hid: 0x11,
        win_vk: 0x4E,
        macos_cg: 0x2D,
        android: 42,
        ohos: 2030,
    }, // N
    KeyEntry {
        hid: 0x12,
        win_vk: 0x4F,
        macos_cg: 0x1F,
        android: 43,
        ohos: 2031,
    }, // O
    KeyEntry {
        hid: 0x13,
        win_vk: 0x50,
        macos_cg: 0x23,
        android: 44,
        ohos: 2032,
    }, // P
    KeyEntry {
        hid: 0x14,
        win_vk: 0x51,
        macos_cg: 0x0C,
        android: 45,
        ohos: 2033,
    }, // Q
    KeyEntry {
        hid: 0x15,
        win_vk: 0x52,
        macos_cg: 0x0F,
        android: 46,
        ohos: 2034,
    }, // R
    KeyEntry {
        hid: 0x16,
        win_vk: 0x53,
        macos_cg: 0x01,
        android: 47,
        ohos: 2035,
    }, // S
    KeyEntry {
        hid: 0x17,
        win_vk: 0x54,
        macos_cg: 0x11,
        android: 48,
        ohos: 2036,
    }, // T
    KeyEntry {
        hid: 0x18,
        win_vk: 0x55,
        macos_cg: 0x20,
        android: 49,
        ohos: 2037,
    }, // U
    KeyEntry {
        hid: 0x19,
        win_vk: 0x56,
        macos_cg: 0x09,
        android: 50,
        ohos: 2038,
    }, // V
    KeyEntry {
        hid: 0x1A,
        win_vk: 0x57,
        macos_cg: 0x0D,
        android: 51,
        ohos: 2039,
    }, // W
    KeyEntry {
        hid: 0x1B,
        win_vk: 0x58,
        macos_cg: 0x07,
        android: 52,
        ohos: 2040,
    }, // X
    KeyEntry {
        hid: 0x1C,
        win_vk: 0x59,
        macos_cg: 0x10,
        android: 53,
        ohos: 2041,
    }, // Y
    KeyEntry {
        hid: 0x1D,
        win_vk: 0x5A,
        macos_cg: 0x06,
        android: 54,
        ohos: 2042,
    }, // Z
    // Top-row digits 1-9, 0
    KeyEntry {
        hid: 0x1E,
        win_vk: 0x31,
        macos_cg: 0x12,
        android: 8,
        ohos: 2001,
    }, // 1
    KeyEntry {
        hid: 0x1F,
        win_vk: 0x32,
        macos_cg: 0x13,
        android: 9,
        ohos: 2002,
    }, // 2
    KeyEntry {
        hid: 0x20,
        win_vk: 0x33,
        macos_cg: 0x14,
        android: 10,
        ohos: 2003,
    }, // 3
    KeyEntry {
        hid: 0x21,
        win_vk: 0x34,
        macos_cg: 0x15,
        android: 11,
        ohos: 2004,
    }, // 4
    KeyEntry {
        hid: 0x22,
        win_vk: 0x35,
        macos_cg: 0x17,
        android: 12,
        ohos: 2005,
    }, // 5
    KeyEntry {
        hid: 0x23,
        win_vk: 0x36,
        macos_cg: 0x16,
        android: 13,
        ohos: 2006,
    }, // 6
    KeyEntry {
        hid: 0x24,
        win_vk: 0x37,
        macos_cg: 0x1A,
        android: 14,
        ohos: 2007,
    }, // 7
    KeyEntry {
        hid: 0x25,
        win_vk: 0x38,
        macos_cg: 0x1C,
        android: 15,
        ohos: 2008,
    }, // 8
    KeyEntry {
        hid: 0x26,
        win_vk: 0x39,
        macos_cg: 0x19,
        android: 16,
        ohos: 2009,
    }, // 9
    KeyEntry {
        hid: 0x27,
        win_vk: 0x30,
        macos_cg: 0x1D,
        android: 7,
        ohos: 2000,
    }, // 0
    // Control / editing / whitespace
    KeyEntry {
        hid: 0x28,
        win_vk: 0x0D,
        macos_cg: 0x24,
        android: 66,
        ohos: 2054,
    }, // Enter
    KeyEntry {
        hid: 0x29,
        win_vk: 0x1B,
        macos_cg: 0x35,
        android: 111,
        ohos: 2070,
    }, // Escape
    KeyEntry {
        hid: 0x2A,
        win_vk: 0x08,
        macos_cg: 0x33,
        android: 67,
        ohos: 2055,
    }, // Backspace
    KeyEntry {
        hid: 0x2B,
        win_vk: 0x09,
        macos_cg: 0x30,
        android: 61,
        ohos: 2049,
    }, // Tab
    KeyEntry {
        hid: 0x2C,
        win_vk: 0x20,
        macos_cg: 0x31,
        android: 62,
        ohos: 2050,
    }, // Space
    // Punctuation
    KeyEntry {
        hid: 0x2D,
        win_vk: 0xBD,
        macos_cg: 0x1B,
        android: 69,
        ohos: 2057,
    }, // -
    KeyEntry {
        hid: 0x2E,
        win_vk: 0xBB,
        macos_cg: 0x18,
        android: 70,
        ohos: 2058,
    }, // =
    KeyEntry {
        hid: 0x2F,
        win_vk: 0xDB,
        macos_cg: 0x21,
        android: 71,
        ohos: 2059,
    }, // [
    KeyEntry {
        hid: 0x30,
        win_vk: 0xDD,
        macos_cg: 0x1E,
        android: 72,
        ohos: 2060,
    }, // ]
    KeyEntry {
        hid: 0x31,
        win_vk: 0xDC,
        macos_cg: 0x2A,
        android: 73,
        ohos: 2061,
    }, // \
    KeyEntry {
        hid: 0x33,
        win_vk: 0xBA,
        macos_cg: 0x29,
        android: 74,
        ohos: 2062,
    }, // ;
    KeyEntry {
        hid: 0x34,
        win_vk: 0xDE,
        macos_cg: 0x27,
        android: 75,
        ohos: 2063,
    }, // '
    KeyEntry {
        hid: 0x35,
        win_vk: 0xC0,
        macos_cg: 0x32,
        android: 68,
        ohos: 2056,
    }, // `
    KeyEntry {
        hid: 0x36,
        win_vk: 0xBC,
        macos_cg: 0x2B,
        android: 55,
        ohos: 2043,
    }, // ,
    KeyEntry {
        hid: 0x37,
        win_vk: 0xBE,
        macos_cg: 0x2F,
        android: 56,
        ohos: 2044,
    }, // .
    KeyEntry {
        hid: 0x38,
        win_vk: 0xBF,
        macos_cg: 0x2C,
        android: 76,
        ohos: 2064,
    }, // /
    KeyEntry {
        hid: 0x39,
        win_vk: 0x14,
        macos_cg: 0x39,
        android: 115,
        ohos: 2074,
    }, // CapsLock
    // Function keys F1-F12
    KeyEntry {
        hid: 0x3A,
        win_vk: 0x70,
        macos_cg: 0x7A,
        android: 131,
        ohos: 2090,
    }, // F1
    KeyEntry {
        hid: 0x3B,
        win_vk: 0x71,
        macos_cg: 0x78,
        android: 132,
        ohos: 2091,
    }, // F2
    KeyEntry {
        hid: 0x3C,
        win_vk: 0x72,
        macos_cg: 0x63,
        android: 133,
        ohos: 2092,
    }, // F3
    KeyEntry {
        hid: 0x3D,
        win_vk: 0x73,
        macos_cg: 0x76,
        android: 134,
        ohos: 2093,
    }, // F4
    KeyEntry {
        hid: 0x3E,
        win_vk: 0x74,
        macos_cg: 0x60,
        android: 135,
        ohos: 2094,
    }, // F5
    KeyEntry {
        hid: 0x3F,
        win_vk: 0x75,
        macos_cg: 0x61,
        android: 136,
        ohos: 2095,
    }, // F6
    KeyEntry {
        hid: 0x40,
        win_vk: 0x76,
        macos_cg: 0x62,
        android: 137,
        ohos: 2096,
    }, // F7
    KeyEntry {
        hid: 0x41,
        win_vk: 0x77,
        macos_cg: 0x64,
        android: 138,
        ohos: 2097,
    }, // F8
    KeyEntry {
        hid: 0x42,
        win_vk: 0x78,
        macos_cg: 0x65,
        android: 139,
        ohos: 2098,
    }, // F9
    KeyEntry {
        hid: 0x43,
        win_vk: 0x79,
        macos_cg: 0x6D,
        android: 140,
        ohos: 2099,
    }, // F10
    KeyEntry {
        hid: 0x44,
        win_vk: 0x7A,
        macos_cg: 0x67,
        android: 141,
        ohos: 2100,
    }, // F11
    KeyEntry {
        hid: 0x45,
        win_vk: 0x7B,
        macos_cg: 0x6F,
        android: 142,
        ohos: 2101,
    }, // F12
    // Navigation cluster
    KeyEntry {
        hid: 0x46,
        win_vk: 0x2C,
        macos_cg: 0x69,
        android: 120,
        ohos: 2079,
    }, // PrintScreen
    KeyEntry {
        hid: 0x47,
        win_vk: 0x91,
        macos_cg: 0x6B,
        android: 116,
        ohos: 2075,
    }, // ScrollLock
    KeyEntry {
        hid: 0x48,
        win_vk: 0x13,
        macos_cg: 0x71,
        android: 121,
        ohos: 2080,
    }, // Pause
    KeyEntry {
        hid: 0x49,
        win_vk: 0x2D,
        macos_cg: 0x72,
        android: 124,
        ohos: 2083,
    }, // Insert/Help
    KeyEntry {
        hid: 0x4A,
        win_vk: 0x24,
        macos_cg: 0x73,
        android: 122,
        ohos: 2081,
    }, // Home
    KeyEntry {
        hid: 0x4B,
        win_vk: 0x21,
        macos_cg: 0x74,
        android: 92,
        ohos: 2068,
    }, // PageUp
    KeyEntry {
        hid: 0x4C,
        win_vk: 0x2E,
        macos_cg: 0x75,
        android: 112,
        ohos: 2071,
    }, // ForwardDelete
    KeyEntry {
        hid: 0x4D,
        win_vk: 0x23,
        macos_cg: 0x77,
        android: 123,
        ohos: 2082,
    }, // End
    KeyEntry {
        hid: 0x4E,
        win_vk: 0x22,
        macos_cg: 0x79,
        android: 93,
        ohos: 2069,
    }, // PageDown
    KeyEntry {
        hid: 0x4F,
        win_vk: 0x27,
        macos_cg: 0x7C,
        android: 22,
        ohos: 2015,
    }, // Right
    KeyEntry {
        hid: 0x50,
        win_vk: 0x25,
        macos_cg: 0x7B,
        android: 21,
        ohos: 2014,
    }, // Left
    KeyEntry {
        hid: 0x51,
        win_vk: 0x28,
        macos_cg: 0x7D,
        android: 20,
        ohos: 2013,
    }, // Down
    KeyEntry {
        hid: 0x52,
        win_vk: 0x26,
        macos_cg: 0x7E,
        android: 19,
        ohos: 2012,
    }, // Up
    // Numpad
    KeyEntry {
        hid: 0x53,
        win_vk: 0x90,
        macos_cg: 0x47,
        android: 143,
        ohos: 2102,
    }, // NumLock/Clear
    KeyEntry {
        hid: 0x54,
        win_vk: 0x6F,
        macos_cg: 0x4B,
        android: 154,
        ohos: 2113,
    }, // KP /
    KeyEntry {
        hid: 0x55,
        win_vk: 0x6A,
        macos_cg: 0x43,
        android: 155,
        ohos: 2114,
    }, // KP *
    KeyEntry {
        hid: 0x56,
        win_vk: 0x6D,
        macos_cg: 0x4E,
        android: 156,
        ohos: 2115,
    }, // KP -
    KeyEntry {
        hid: 0x57,
        win_vk: 0x6B,
        macos_cg: 0x45,
        android: 157,
        ohos: 2116,
    }, // KP +
    KeyEntry {
        hid: 0x58,
        win_vk: 0x0D,
        macos_cg: 0x4C,
        android: 160,
        ohos: 2119,
    }, // KP Enter
    KeyEntry {
        hid: 0x59,
        win_vk: 0x61,
        macos_cg: 0x53,
        android: 145,
        ohos: 2104,
    }, // KP 1
    KeyEntry {
        hid: 0x5A,
        win_vk: 0x62,
        macos_cg: 0x54,
        android: 146,
        ohos: 2105,
    }, // KP 2
    KeyEntry {
        hid: 0x5B,
        win_vk: 0x63,
        macos_cg: 0x55,
        android: 147,
        ohos: 2106,
    }, // KP 3
    KeyEntry {
        hid: 0x5C,
        win_vk: 0x64,
        macos_cg: 0x56,
        android: 148,
        ohos: 2107,
    }, // KP 4
    KeyEntry {
        hid: 0x5D,
        win_vk: 0x65,
        macos_cg: 0x57,
        android: 149,
        ohos: 2108,
    }, // KP 5
    KeyEntry {
        hid: 0x5E,
        win_vk: 0x66,
        macos_cg: 0x58,
        android: 150,
        ohos: 2109,
    }, // KP 6
    KeyEntry {
        hid: 0x5F,
        win_vk: 0x67,
        macos_cg: 0x59,
        android: 151,
        ohos: 2110,
    }, // KP 7
    KeyEntry {
        hid: 0x60,
        win_vk: 0x68,
        macos_cg: 0x5B,
        android: 152,
        ohos: 2111,
    }, // KP 8
    KeyEntry {
        hid: 0x61,
        win_vk: 0x69,
        macos_cg: 0x5C,
        android: 153,
        ohos: 2112,
    }, // KP 9
    KeyEntry {
        hid: 0x62,
        win_vk: 0x60,
        macos_cg: 0x52,
        android: 144,
        ohos: 2103,
    }, // KP 0
    KeyEntry {
        hid: 0x63,
        win_vk: 0x6E,
        macos_cg: 0x41,
        android: 158,
        ohos: 2117,
    }, // KP .
    // Modifiers (Left & Right)
    KeyEntry {
        hid: 0xE0,
        win_vk: 0xA2,
        macos_cg: 0x3B,
        android: 113,
        ohos: 2072,
    }, // Left Ctrl
    KeyEntry {
        hid: 0xE1,
        win_vk: 0xA0,
        macos_cg: 0x38,
        android: 59,
        ohos: 2047,
    }, // Left Shift
    KeyEntry {
        hid: 0xE2,
        win_vk: 0xA4,
        macos_cg: 0x3A,
        android: 57,
        ohos: 2045,
    }, // Left Alt/Option
    KeyEntry {
        hid: 0xE3,
        win_vk: 0x5B,
        macos_cg: 0x37,
        android: 117,
        ohos: 2076,
    }, // Left Meta/Cmd/Win
    KeyEntry {
        hid: 0xE4,
        win_vk: 0xA3,
        macos_cg: 0x3E,
        android: 114,
        ohos: 2073,
    }, // Right Ctrl
    KeyEntry {
        hid: 0xE5,
        win_vk: 0xA1,
        macos_cg: 0x3C,
        android: 60,
        ohos: 2048,
    }, // Right Shift
    KeyEntry {
        hid: 0xE6,
        win_vk: 0xA5,
        macos_cg: 0x3D,
        android: 58,
        ohos: 2046,
    }, // Right Alt/Option
    KeyEntry {
        hid: 0xE7,
        win_vk: 0x5C,
        macos_cg: 0x36,
        android: 118,
        ohos: 2077,
    }, // Right Meta/Cmd/Win
];

pub const HID_LEFT_CTRL: u32 = 0xE0;
pub const HID_LEFT_META: u32 = 0xE3;
pub const HID_RIGHT_CTRL: u32 = 0xE4;
pub const HID_RIGHT_META: u32 = 0xE7;

/// Convert a platform-native keycode in `domain` into canonical USB HID Usage ID.
pub fn native_to_hid(domain: KeyDomain, code: u32) -> Option<u32> {
    match domain {
        KeyDomain::Hid => Some(code),
        KeyDomain::WinVk => {
            // Normalize generic Win32 modifier VKs to left-side canonical HID usages.
            match code {
                0x11 => return Some(HID_LEFT_CTRL),
                0x10 => return Some(0xE1),
                0x12 => return Some(0xE2),
                _ => {}
            }
            KEY_TABLE.iter().find(|e| e.win_vk == code).map(|e| e.hid)
        }
        KeyDomain::MacOsCg => KEY_TABLE.iter().find(|e| e.macos_cg == code).map(|e| e.hid),
        KeyDomain::Android => KEY_TABLE.iter().find(|e| e.android == code).map(|e| e.hid),
        KeyDomain::Ohos => KEY_TABLE.iter().find(|e| e.ohos == code).map(|e| e.hid),
    }
}

/// Convert a canonical USB HID Usage ID into the target domain's native keycode.
pub fn hid_to_native(hid: u32, target_domain: KeyDomain) -> Option<u32> {
    if target_domain == KeyDomain::Hid {
        return Some(hid);
    }
    let entry = KEY_TABLE.iter().find(|e| e.hid == hid)?;
    let out = match target_domain {
        KeyDomain::Hid => entry.hid,
        KeyDomain::WinVk => entry.win_vk,
        KeyDomain::MacOsCg => entry.macos_cg,
        KeyDomain::Android => entry.android,
        KeyDomain::Ohos => entry.ohos,
    };
    (out != NO_KEY).then_some(out)
}

fn should_swap_cmd_ctrl(src_domain: KeyDomain, client_os: OsKind, host_os: OsKind) -> bool {
    let client_is_mac = client_os == OsKind::MacOs || src_domain == KeyDomain::MacOsCg;
    let host_is_mac = host_os == OsKind::MacOs;
    let host_is_non_mac_desktop = matches!(host_os, OsKind::Windows | OsKind::Linux);
    let client_is_non_mac = matches!(
        client_os,
        OsKind::Windows | OsKind::Linux | OsKind::Android | OsKind::HarmonyOs
    ) || matches!(
        src_domain,
        KeyDomain::WinVk | KeyDomain::Android | KeyDomain::Ohos
    );

    (client_is_mac && host_is_non_mac_desktop) || (client_is_non_mac && host_is_mac)
}

fn swap_modifier_bits(modifiers: u32) -> u32 {
    let has_ctrl = (modifiers & KeyModifiers::CTRL) != 0;
    let has_meta = (modifiers & KeyModifiers::META) != 0;
    let mut out = modifiers & !(KeyModifiers::CTRL | KeyModifiers::META);
    if has_ctrl {
        out |= KeyModifiers::META;
    }
    if has_meta {
        out |= KeyModifiers::CTRL;
    }
    out
}

fn swap_hid_ctrl_meta(hid: u32) -> u32 {
    match hid {
        HID_LEFT_CTRL => HID_LEFT_META,
        HID_LEFT_META => HID_LEFT_CTRL,
        HID_RIGHT_CTRL => HID_RIGHT_META,
        HID_RIGHT_META => HID_RIGHT_CTRL,
        other => other,
    }
}

/// Translate any client keycode + modifiers into the remote host OS's native keycode,
/// applying smart `Cmd <-> Ctrl` swapping when bridging macOS <-> Windows/Linux/Mobile.
pub fn translate_keyboard_event(
    src_domain: KeyDomain,
    src_code: u32,
    src_modifiers: u32,
    client_os: OsKind,
    host_os: OsKind,
    policy: KeymapPolicy,
) -> TranslatedKey {
    let target_domain = if host_os == OsKind::Unknown {
        src_domain
    } else {
        host_os.native_key_domain()
    };

    let swap = policy.auto_swap_cmd_ctrl && should_swap_cmd_ctrl(src_domain, client_os, host_os);
    let mut hid = native_to_hid(src_domain, src_code).unwrap_or(0);
    let mut modifiers = src_modifiers;

    if swap {
        modifiers = swap_modifier_bits(modifiers);
        if hid != 0 {
            hid = swap_hid_ctrl_meta(hid);
        }
    }

    let target_code = if hid != 0 {
        hid_to_native(hid, target_domain).unwrap_or(src_code)
    } else {
        src_code
    };

    TranslatedKey {
        hid_usage: hid,
        target_code,
        target_modifiers: modifiers,
    }
}
