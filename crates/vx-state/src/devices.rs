use std::collections::HashMap;

use parking_lot::RwLock;
use serde::{Deserialize, Serialize};
use vx_protocol::{
    DirectoryEntry, VX_CODEC_AV1, VX_CODEC_HEVC, VX_FRAME_HDR10, VX_FRAME_HDR_VIVID,
    VX_FRAME_YUV444,
};

use crate::identity::{format_device_id_grouped, normalize_device_id, now_unix_ms};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ConnectionKind {
    Lan,
    Ipv6,
    P2p,
    Relay,
}

impl ConnectionKind {
    pub fn as_route_str(self) -> &'static str {
        match self {
            Self::Lan => "lan",
            Self::Ipv6 => "ipv6",
            Self::P2p => "p2p",
            Self::Relay => "relay",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceCapabilities {
    pub max_width: u32,
    pub max_height: u32,
    pub max_hz: u32,
    pub hevc: bool,
    pub av1: bool,
    pub yuv444: bool,
    pub hdr: bool,
}

impl Default for DeviceCapabilities {
    fn default() -> Self {
        Self {
            max_width: 3840,
            max_height: 2160,
            max_hz: 120,
            hevc: true,
            av1: true,
            yuv444: true,
            hdr: true,
        }
    }
}

impl DeviceCapabilities {
    pub fn from_flags(flags: u32) -> Self {
        if flags == 0 {
            return Self::default();
        }
        Self {
            max_width: 3840,
            max_height: 2160,
            max_hz: 120,
            hevc: (flags & VX_CODEC_HEVC) != 0,
            av1: (flags & VX_CODEC_AV1) != 0,
            yuv444: (flags & VX_FRAME_YUV444) != 0,
            hdr: (flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0,
        }
    }
}

/// Standardized device entry serialized by `vx_engine_poll_devices_json()` per §5.2.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceRecord {
    pub device_id: String,
    pub display_id: String,
    pub name: String,
    pub os: String,
    #[serde(default)]
    pub os_code: u32,
    /// Endpoint list in `"ip:port"` or `"[ipv6]:port"` form.
    pub addresses: Vec<String>,
    pub port: u16,
    pub route_hint: ConnectionKind,
    pub online: bool,
    pub trusted: bool,
    pub capabilities: DeviceCapabilities,
    #[serde(default)]
    pub mac_addrs: Vec<String>,
    pub rtt_ms: Option<f32>,
    pub last_seen_unix_ms: u64,
}

fn format_endpoint(addr: &str, port: u16) -> String {
    if addr.starts_with('[') && addr.contains("]:") {
        return addr.to_string();
    }
    // Check if IPv4 already has `:port`
    if addr.matches(':').count() == 1 && !addr.starts_with('[') {
        return addr.to_string();
    }
    if addr.contains(':') {
        format!("[{addr}]:{port}")
    } else {
        format!("{addr}:{port}")
    }
}

/// Thread-safe registry of discovered LAN/IPv6/relay/saved Velox peers.
#[derive(Default)]
pub struct DeviceRegistry {
    devices: RwLock<HashMap<String, DeviceRecord>>,
}

impl DeviceRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn upsert(&self, mut record: DeviceRecord) {
        let norm_id = normalize_device_id(&record.device_id);
        if norm_id.is_empty() {
            return;
        }
        record.device_id = norm_id.clone();
        record.display_id = format_device_id_grouped(&norm_id);
        record.addresses = record
            .addresses
            .into_iter()
            .map(|a| format_endpoint(&a, record.port))
            .collect();
        if record.last_seen_unix_ms == 0 {
            record.last_seen_unix_ms = now_unix_ms();
        }
        let mut map = self.devices.write();
        if record.online && !record.addresses.is_empty() {
            let now = record.last_seen_unix_ms;
            // Prune stale/offline untrusted ghost records that previously owned the exact same ip:port
            // (e.g., when a peer reinstalled or switched from a service worker to the desktop app).
            map.retain(|other_id, other| {
                if other_id == &norm_id || other.trusted {
                    return true;
                }
                let shares_endpoint = other
                    .addresses
                    .iter()
                    .any(|a| record.addresses.contains(a));
                if !shares_endpoint {
                    return true;
                }
                let stale = now.saturating_sub(other.last_seen_unix_ms) > 15_000;
                other.online && !stale
            });
        }
        if let Some(existing) = map.get(&norm_id) {
            record.trusted |= existing.trusted;
            if record.os_code == 0 {
                record.os_code = existing.os_code;
            }
            for addr in &existing.addresses {
                if !record.addresses.contains(addr) {
                    record.addresses.push(addr.clone());
                }
            }
            for mac in &existing.mac_addrs {
                if !record.mac_addrs.contains(mac) {
                    record.mac_addrs.push(mac.clone());
                }
            }
        }
        map.insert(norm_id, record);
    }

    /// Merge live WAN online presence directory entries returned by `vx-relay` into the local registry.
    pub fn merge_relay_presence(&self, local_device_id: &str, entries: &[DirectoryEntry]) {
        let local_norm = normalize_device_id(local_device_id);
        let mut online_ids = std::collections::HashSet::new();

        for entry in entries {
            let norm = normalize_device_id(&entry.device_id);
            if norm.is_empty() || norm == local_norm {
                continue;
            }
            online_ids.insert(norm.clone());

            let mut addrs = Vec::new();
            for a in &entry.local_addrs {
                addrs.push(format_endpoint(a, entry.host_port));
            }
            if let Some(ref refl) = entry.reflexive_addr {
                let ep = format_endpoint(refl, entry.host_port);
                if !addrs.contains(&ep) {
                    addrs.push(ep);
                }
            }
            let route_hint = if addrs.iter().any(|a| a.starts_with('[')) {
                ConnectionKind::Ipv6
            } else if entry.reflexive_addr.is_some() {
                ConnectionKind::P2p
            } else {
                ConnectionKind::Relay
            };

            self.upsert(DeviceRecord {
                device_id: norm,
                display_id: String::new(),
                name: entry.name.clone(),
                os: entry.os.clone(),
                os_code: entry.os_code,
                addresses: addrs,
                port: entry.host_port,
                route_hint,
                online: true,
                trusted: false,
                capabilities: DeviceCapabilities::from_flags(entry.capabilities),
                mac_addrs: entry.mac_addrs.clone(),
                rtt_ms: None,
                last_seen_unix_ms: entry.last_seen_unix_ms,
            });
        }

        // Mark non-LAN relay-discovered entries offline if absent from fresh directory snapshot.
        let mut map = self.devices.write();
        for (id, rec) in map.iter_mut() {
            if rec.route_hint != ConnectionKind::Lan && !online_ids.contains(id) {
                rec.online = false;
            }
        }
    }

    pub fn mark_offline(&self, device_id: &str) {
        let norm_id = normalize_device_id(device_id);
        let mut map = self.devices.write();
        if let Some(entry) = map.get_mut(&norm_id) {
            entry.online = false;
        }
    }

    pub fn set_trusted(&self, device_id: &str, trusted: bool) {
        let norm_id = normalize_device_id(device_id);
        let mut map = self.devices.write();
        if let Some(entry) = map.get_mut(&norm_id) {
            entry.trusted = trusted;
        }
    }

    pub fn get(&self, device_id: &str) -> Option<DeviceRecord> {
        let norm_id = normalize_device_id(device_id);
        self.devices.read().get(&norm_id).cloned()
    }

    pub fn resolve_target_endpoint(&self, device_id: &str) -> Option<String> {
        let rec = self.get(device_id)?;
        rec.addresses.first().cloned()
    }

    /// Prune ephemeral untrusted devices that have not been seen within `ttl_ms`.
    pub fn prune_stale(&self, ttl_ms: u64) {
        let cutoff = now_unix_ms().saturating_sub(ttl_ms);
        let mut map = self.devices.write();
        map.retain(|_, rec| {
            if rec.last_seen_unix_ms >= cutoff {
                true
            } else if rec.trusted {
                rec.online = false;
                true
            } else {
                false
            }
        });
    }

    pub fn snapshot(&self) -> Vec<DeviceRecord> {
        let mut list: Vec<DeviceRecord> = self.devices.read().values().cloned().collect();
        list.sort_by(|a, b| {
            b.online
                .cmp(&a.online)
                .then_with(|| b.trusted.cmp(&a.trusted))
                .then_with(|| a.device_id.cmp(&b.device_id))
        });
        list
    }

    pub fn to_json_string(&self) -> String {
        serde_json::to_string(&self.snapshot()).unwrap_or_else(|_| "[]".to_string())
    }
}
