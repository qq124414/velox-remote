use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use parking_lot::{Mutex, RwLock};
use serde::{Deserialize, Serialize};
use vx_protocol::{ClientCapabilities, FsListing, MonitorInfo};

use crate::devices::DeviceRegistry;
use crate::identity::{current_os_tag, now_unix_ms, IdentityManager};
use crate::telemetry::TelemetryAggregator;

/// Standardized `config_json` schema accepted by `vx_engine_create()` per §5.2.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct EngineConfig {
    #[serde(alias = "state_dir")]
    pub data_dir: Option<String>,
    pub device_name: Option<String>,
    #[serde(alias = "os_kind")]
    pub os_type: Option<String>,
    #[serde(alias = "relay_server")]
    pub relay_addr: Option<String>,
    pub stun_server: Option<String>,
    pub receive_dir: Option<String>,
    pub preferred_codec: Option<String>,
    pub enable_mdns: Option<bool>,
    pub enable_ipv6: Option<bool>,
    pub enable_os_clipboard: Option<bool>,
    pub max_bitrate_kbps: Option<u32>,
}

/// Standardized event schema returned by `vx_engine_poll_events_json()`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum SessionEvent {
    ConnectionChanged {
        state: u32,
        peer_id: String,
        route: String,
        timestamp_ms: u64,
    },
    Reconnecting {
        attempt: u32,
        delay_ms: u32,
        peer_target: String,
        timestamp_ms: u64,
    },
    CursorCaptureChanged {
        captured: bool,
        timestamp_ms: u64,
    },
    MonitorsUpdated {
        count: usize,
        timestamp_ms: u64,
    },
    FsListingReady {
        req_id: u64,
        path: String,
        entry_count: usize,
        timestamp_ms: u64,
    },
    TransferUpdated {
        transfer_id: u64,
        state: String,
        progress: f32,
        mbps: f32,
        timestamp_ms: u64,
    },
    ClipboardFiles {
        paths: Vec<String>,
        timestamp_ms: u64,
    },
    FileReceived {
        filename: String,
        path: String,
        bytes: u64,
        blake3_ok: bool,
        mbps: f32,
        timestamp_ms: u64,
    },
    FileSent {
        filename: String,
        bytes: u64,
        blake3_ok: bool,
        mbps: f32,
        timestamp_ms: u64,
    },
    Error {
        code: i32,
        message: String,
        timestamp_ms: u64,
    },
    Info {
        message: String,
        timestamp_ms: u64,
    },
}

pub fn default_os_code() -> u32 {
    match current_os_tag() {
        "macos" => 1,
        "windows" => 2,
        "android" => 3,
        "ohos" => 4,
        "linux" => 5,
        _ => 0,
    }
}

/// Shared state tree owned by an active Velox engine instance.
pub struct EngineState {
    pub config: EngineConfig,
    pub identity: IdentityManager,
    pub devices: Arc<DeviceRegistry>,
    pub telemetry: TelemetryAggregator,
    relay_server: RwLock<Option<String>>,
    receive_dir: RwLock<PathBuf>,
    last_error: RwLock<String>,
    events: Mutex<VecDeque<SessionEvent>>,
    monitors: RwLock<Vec<MonitorInfo>>,
    latest_fs_listing: RwLock<Option<FsListing>>,
    client_capabilities: RwLock<ClientCapabilities>,
    local_os_code: AtomicU32,
    remote_host_os_code: AtomicU32,
    reconnect_policy: RwLock<(bool, u32)>,
}

impl EngineState {
    pub fn new(config: EngineConfig) -> Arc<Self> {
        let storage_path = config
            .data_dir
            .as_ref()
            .filter(|s| !s.trim().is_empty())
            .map(|dir| PathBuf::from(dir).join("identity.json"));

        let identity = IdentityManager::load_or_create(
            storage_path,
            config.device_name.clone(),
            config.os_type.clone(),
        );

        let receive_dir = config
            .receive_dir
            .as_ref()
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(std::env::temp_dir);

        let relay_server = config.relay_addr.clone();
        let local_os = match identity.os_kind().to_ascii_lowercase().as_str() {
            "macos" | "darwin" => 1,
            "windows" => 2,
            "android" => 3,
            "ohos" | "harmonyos" => 4,
            "linux" => 5,
            _ => default_os_code(),
        };

        Arc::new(Self {
            config,
            identity,
            devices: Arc::new(DeviceRegistry::new()),
            telemetry: TelemetryAggregator::default(),
            relay_server: RwLock::new(relay_server),
            receive_dir: RwLock::new(receive_dir),
            last_error: RwLock::new(String::new()),
            events: Mutex::new(VecDeque::with_capacity(64)),
            monitors: RwLock::new(Vec::new()),
            latest_fs_listing: RwLock::new(None),
            client_capabilities: RwLock::new(ClientCapabilities::default()),
            local_os_code: AtomicU32::new(local_os),
            remote_host_os_code: AtomicU32::new(0),
            reconnect_policy: RwLock::new((true, 30_000)),
        })
    }

    pub fn set_relay_server(&self, addr: Option<String>) {
        *self.relay_server.write() = addr.filter(|s| !s.trim().is_empty());
    }

    pub fn relay_server(&self) -> Option<String> {
        self.relay_server.read().clone()
    }

    pub fn set_receive_dir(&self, dir: PathBuf) {
        *self.receive_dir.write() = dir;
    }

    pub fn receive_dir(&self) -> PathBuf {
        self.receive_dir.read().clone()
    }

    pub fn set_local_os_code(&self, code: u32) {
        self.local_os_code.store(code, Ordering::Relaxed);
    }

    pub fn local_os_code(&self) -> u32 {
        self.local_os_code.load(Ordering::Relaxed)
    }

    pub fn set_remote_host_os_code(&self, code: u32) {
        self.remote_host_os_code.store(code, Ordering::Relaxed);
    }

    pub fn remote_host_os_code(&self) -> u32 {
        self.remote_host_os_code.load(Ordering::Relaxed)
    }

    pub fn set_client_capabilities(&self, caps: ClientCapabilities) {
        *self.client_capabilities.write() = caps;
    }

    pub fn client_capabilities(&self) -> ClientCapabilities {
        *self.client_capabilities.read()
    }

    pub fn set_reconnect_policy(&self, enabled: bool, max_duration_ms: u32) {
        *self.reconnect_policy.write() = (enabled, max_duration_ms.clamp(1_000, 300_000));
    }

    pub fn reconnect_policy(&self) -> (bool, u32) {
        *self.reconnect_policy.read()
    }

    pub fn set_monitors_list(&self, monitors: Vec<MonitorInfo>) {
        let count = monitors.len();
        let active = monitors
            .iter()
            .find(|m| m.is_primary)
            .map(|m| m.index)
            .unwrap_or(0);
        if count > 0 {
            self.telemetry.set_monitors(count as u32, active);
        }
        *self.monitors.write() = monitors;
        self.push_event(SessionEvent::MonitorsUpdated {
            count,
            timestamp_ms: now_unix_ms(),
        });
    }

    pub fn monitors_list(&self) -> Vec<MonitorInfo> {
        self.monitors.read().clone()
    }

    pub fn monitors_json(&self) -> String {
        serde_json::to_string(&*self.monitors.read()).unwrap_or_else(|_| "[]".to_string())
    }

    pub fn set_fs_listing(&self, listing: FsListing) {
        self.push_event(SessionEvent::FsListingReady {
            req_id: listing.req_id,
            path: listing.path.clone(),
            entry_count: listing.entries.len(),
            timestamp_ms: now_unix_ms(),
        });
        *self.latest_fs_listing.write() = Some(listing);
    }

    pub fn latest_fs_listing_json(&self) -> String {
        match &*self.latest_fs_listing.read() {
            Some(l) => serde_json::to_string(l).unwrap_or_else(|_| "{}".to_string()),
            None => "{}".to_string(),
        }
    }

    pub fn set_last_error(&self, err: impl Into<String>) {
        *self.last_error.write() = err.into();
    }

    pub fn last_error(&self) -> String {
        self.last_error.read().clone()
    }

    pub fn push_event(&self, event: SessionEvent) {
        let mut q = self.events.lock();
        if q.len() >= 256 {
            q.pop_front();
        }
        q.push_back(event);
    }

    pub fn push_connection_changed(&self, state: u32, peer_id: impl Into<String>, route: &str) {
        self.push_event(SessionEvent::ConnectionChanged {
            state,
            peer_id: peer_id.into(),
            route: route.to_string(),
            timestamp_ms: now_unix_ms(),
        });
    }

    pub fn push_error(&self, code: i32, message: impl Into<String>) {
        let msg = message.into();
        self.set_last_error(&msg);
        self.push_event(SessionEvent::Error {
            code,
            message: msg,
            timestamp_ms: now_unix_ms(),
        });
    }

    pub fn push_info(&self, message: impl Into<String>) {
        self.push_event(SessionEvent::Info {
            message: message.into(),
            timestamp_ms: now_unix_ms(),
        });
    }

    pub fn drain_events_json(&self) -> String {
        let mut q = self.events.lock();
        let drained: Vec<SessionEvent> = q.drain(..).collect();
        serde_json::to_string(&drained).unwrap_or_else(|_| "[]".to_string())
    }
}
