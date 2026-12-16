pub mod devices;
pub mod identity;
pub mod session;
pub mod telemetry;

pub use devices::{ConnectionKind, DeviceCapabilities, DeviceRecord, DeviceRegistry};
pub use identity::{format_device_id_grouped, normalize_device_id, IdentityManager, TrustedPeer};
pub use session::{EngineConfig, EngineState, SessionEvent};
pub use telemetry::{ConnectionState, TelemetryAggregator, TelemetrySnapshot};
