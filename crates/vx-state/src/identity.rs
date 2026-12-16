use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use parking_lot::RwLock;
use rand::rngs::OsRng;
use rand::Rng;
use serde::{Deserialize, Serialize};

use zeroize::Zeroize;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrustedPeer {
    pub device_id: String,
    pub trust_token: String,
    pub trusted_at_unix_ms: u64,
}

impl Drop for TrustedPeer {
    fn drop(&mut self) {
        self.trust_token.zeroize();
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PersistedIdentity {
    device_id: String,
    verify_pin: String,
    device_name: String,
    os_kind: String,
    trusted_peers: HashMap<String, TrustedPeer>,
}

impl Drop for PersistedIdentity {
    fn drop(&mut self) {
        self.verify_pin.zeroize();
    }
}

/// Manages local 9-digit Device ID, rotatable 6-digit verification PIN, and trusted device tokens.
pub struct IdentityManager {
    inner: RwLock<PersistedIdentity>,
    storage_path: Option<PathBuf>,
}

impl IdentityManager {
    pub fn load_or_create(
        storage_path: Option<PathBuf>,
        device_name: Option<String>,
        os_kind: Option<String>,
    ) -> Self {
        let default_name = device_name
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(default_device_name);
        let default_os = os_kind
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| current_os_tag().to_string());

        if let Some(ref path) = storage_path {
            if let Ok(raw) = fs::read_to_string(path) {
                if let Ok(mut persisted) = serde_json::from_str::<PersistedIdentity>(&raw) {
                    if is_valid_device_id(&persisted.device_id)
                        && is_valid_pin(&persisted.verify_pin)
                    {
                        if !default_name.is_empty() && persisted.device_name.is_empty() {
                            persisted.device_name = default_name;
                        }
                        if persisted.os_kind.is_empty() {
                            persisted.os_kind = default_os;
                        }
                        return Self {
                            inner: RwLock::new(persisted),
                            storage_path,
                        };
                    }
                }
            }
        }

        let created = PersistedIdentity {
            device_id: generate_device_id(),
            verify_pin: generate_verify_pin(),
            device_name: default_name,
            os_kind: default_os,
            trusted_peers: HashMap::new(),
        };

        let mgr = Self {
            inner: RwLock::new(created),
            storage_path,
        };
        let _ = mgr.persist();
        mgr
    }

    pub fn device_id(&self) -> String {
        self.inner.read().device_id.clone()
    }

    pub fn verify_pin(&self) -> String {
        self.inner.read().verify_pin.clone()
    }

    pub fn device_name(&self) -> String {
        self.inner.read().device_name.clone()
    }

    pub fn os_kind(&self) -> String {
        self.inner.read().os_kind.clone()
    }

    /// Generate a fresh cryptographically random 6-digit PIN and persist it.
    pub fn refresh_verify_pin(&self) -> String {
        let new_pin = generate_verify_pin();
        {
            let mut guard = self.inner.write();
            guard.verify_pin.zeroize();
            guard.verify_pin = new_pin.clone();
        }
        let _ = self.persist();
        new_pin
    }

    /// Set an explicit 6-digit PIN (or regenerate random if `None`).
    pub fn set_verify_pin(&self, pin: Option<&str>) -> Result<String, &'static str> {
        let next = match pin {
            Some(p) => {
                let trimmed = p.trim();
                if !is_valid_pin(trimmed) {
                    return Err("verify PIN must be exactly 6 ASCII digits");
                }
                trimmed.to_string()
            }
            None => generate_verify_pin(),
        };
        {
            let mut guard = self.inner.write();
            guard.verify_pin.zeroize();
            guard.verify_pin = next.clone();
        }
        let _ = self.persist();
        Ok(next)
    }

    /// Constant-time authentication check against either active 6-digit PIN or trusted peer token.
    pub fn authorize_client(
        &self,
        client_device_id: &str,
        provided_pin: &str,
        provided_trust_token: Option<&str>,
    ) -> bool {
        let guard = self.inner.read();
        let norm_id = normalize_device_id(client_device_id);
        if let Some(peer) = guard.trusted_peers.get(&norm_id) {
            if let Some(tok) = provided_trust_token {
                if !peer.trust_token.is_empty()
                    && constant_time_eq(peer.trust_token.as_bytes(), tok.as_bytes())
                {
                    return true;
                }
            }
            // If explicitly trusted with empty token (locally approved by user), allow direct pairing.
            if peer.trust_token.is_empty() {
                return true;
            }
        }
        constant_time_eq(guard.verify_pin.as_bytes(), provided_pin.trim().as_bytes())
    }

    /// Trust or untrust a peer 9-digit device ID. Returns the issued trust token when trusted.
    pub fn set_trusted(&self, peer_device_id: &str, trusted: bool) -> Option<String> {
        let norm = normalize_device_id(peer_device_id);
        if !is_valid_device_id(&norm) {
            return None;
        }
        let result = {
            let mut guard = self.inner.write();
            if trusted {
                let token = guard
                    .trusted_peers
                    .get(&norm)
                    .map(|p| p.trust_token.clone())
                    .filter(|t| !t.is_empty())
                    .unwrap_or_else(generate_trust_token);
                guard.trusted_peers.insert(
                    norm.clone(),
                    TrustedPeer {
                        device_id: norm,
                        trust_token: token.clone(),
                        trusted_at_unix_ms: now_unix_ms(),
                    },
                );
                Some(token)
            } else {
                guard.trusted_peers.remove(&norm);
                None
            }
        };
        let _ = self.persist();
        result
    }

    /// Issue and store a persistent trust token for an already PIN-authenticated client.
    pub fn issue_trust_token(&self, peer_device_id: &str) -> Option<String> {
        self.set_trusted(peer_device_id, true)
    }

    /// Persist a host-issued trust token indexed by the remote host's 9-digit Device ID
    /// for automatic passwordless reconnect & trusted re-entry.
    pub fn store_peer_trust_token(&self, host_device_id: &str, trust_token: &str) {
        let norm = normalize_device_id(host_device_id);
        if !is_valid_device_id(&norm) || trust_token.trim().is_empty() {
            return;
        }
        {
            let mut guard = self.inner.write();
            guard.trusted_peers.insert(
                norm.clone(),
                TrustedPeer {
                    device_id: norm,
                    trust_token: trust_token.to_string(),
                    trusted_at_unix_ms: now_unix_ms(),
                },
            );
        }
        let _ = self.persist();
    }

    pub fn is_trusted(&self, peer_device_id: &str) -> bool {
        let norm = normalize_device_id(peer_device_id);
        self.inner.read().trusted_peers.contains_key(&norm)
    }

    pub fn trust_token_for(&self, peer_device_id: &str) -> Option<String> {
        let norm = normalize_device_id(peer_device_id);
        self.inner
            .read()
            .trusted_peers
            .get(&norm)
            .map(|p| p.trust_token.clone())
    }

    pub fn list_trusted(&self) -> Vec<TrustedPeer> {
        self.inner.read().trusted_peers.values().cloned().collect()
    }

    fn persist(&self) -> std::io::Result<()> {
        let Some(ref path) = self.storage_path else {
            return Ok(());
        };
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let snapshot = self.inner.read().clone();
        let json = serde_json::to_string_pretty(&snapshot)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
        write_atomic(path, json.as_bytes())
    }
}

fn write_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, data)?;
    fs::rename(&tmp, path)?;
    Ok(())
}

pub fn generate_device_id() -> String {
    let n: u32 = OsRng.gen_range(100_000_000..=999_999_999);
    format!("{n:09}")
}

pub fn generate_verify_pin() -> String {
    let n: u32 = OsRng.gen_range(0..1_000_000);
    format!("{n:06}")
}

pub fn generate_trust_token() -> String {
    let mut bytes = [0u8; 16];
    OsRng.fill(&mut bytes);
    let mut out = String::with_capacity(32);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

pub fn normalize_device_id(raw: &str) -> String {
    raw.chars().filter(|c| c.is_ascii_digit()).collect()
}

pub fn format_device_id_grouped(id: &str) -> String {
    let digits = normalize_device_id(id);
    if digits.len() == 9 {
        format!("{} {} {}", &digits[0..3], &digits[3..6], &digits[6..9])
    } else {
        digits
    }
}

pub fn is_valid_device_id(id: &str) -> bool {
    id.len() == 9 && id.bytes().all(|b| b.is_ascii_digit())
}

pub fn is_valid_pin(pin: &str) -> bool {
    pin.len() == 6 && pin.bytes().all(|b| b.is_ascii_digit())
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn default_device_name() -> String {
    std::env::var("HOSTNAME")
        .or_else(|_| std::env::var("COMPUTERNAME"))
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| format!("Velox-{}", current_os_tag()))
}

pub fn current_os_tag() -> &'static str {
    if cfg!(target_os = "macos") {
        "macos"
    } else if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "android") {
        "android"
    } else if cfg!(target_os = "linux") {
        "linux"
    } else {
        "ohos"
    }
}

pub fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64)
}
