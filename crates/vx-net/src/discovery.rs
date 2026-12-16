use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use vx_protocol::MDNS_SERVICE_TYPE;
use vx_state::{ConnectionKind, DeviceCapabilities, DeviceRecord, DeviceRegistry};

use crate::socket::{enumerate_local_ips, ip_dial_priority, is_dialable_ip};

/// Real `mdns-sd` local-network discovery and advertisement for `_velox-remote._udp.local.`.
pub struct MdnsDiscovery {
    daemon: Option<ServiceDaemon>,
    registered_fullname: Option<String>,
    stop_flag: Arc<AtomicBool>,
}

impl MdnsDiscovery {
    pub fn start(registry: Arc<DeviceRegistry>, local_device_id: String) -> Self {
        let stop_flag = Arc::new(AtomicBool::new(false));
        let daemon = match ServiceDaemon::new() {
            Ok(d) => Some(d),
            Err(e) => {
                tracing::warn!("mDNS daemon unavailable: {e}");
                None
            }
        };

        if let Some(ref d) = daemon {
            match d.browse(MDNS_SERVICE_TYPE) {
                Ok(receiver) => {
                    let stop = Arc::clone(&stop_flag);
                    std::thread::Builder::new()
                        .name("vx-mdns-browse".into())
                        .spawn(move || {
                            while !stop.load(Ordering::Relaxed) {
                                match receiver.recv_timeout(std::time::Duration::from_millis(250)) {
                                    Ok(ServiceEvent::ServiceResolved(info)) => {
                                        handle_resolved(&registry, &local_device_id, &info);
                                    }
                                    Ok(ServiceEvent::ServiceRemoved(_ty, fullname)) => {
                                        if let Some(id) = extract_id_from_fullname(&fullname) {
                                            registry.mark_offline(&id);
                                        }
                                    }
                                    Ok(_) => {}
                                    Err(err) if err.to_string().contains("timed out") => {}
                                    Err(_) => break,
                                }
                            }
                        })
                        .ok();
                }
                Err(e) => {
                    tracing::warn!("failed to browse {MDNS_SERVICE_TYPE}: {e}");
                }
            }
        }

        Self {
            daemon,
            registered_fullname: None,
            stop_flag,
        }
    }

    pub fn advertise_host(
        &mut self,
        device_id: &str,
        device_name: &str,
        os_kind: &str,
        port: u16,
        capabilities: u32,
    ) {
        let Some(ref daemon) = self.daemon else {
            return;
        };
        if let Some(prev) = self.registered_fullname.take() {
            let _ = daemon.unregister(&prev);
        }

        let instance_name = format!("velox-{device_id}");
        let host_name = format!("velox-{device_id}.local.");
        let mut props = HashMap::new();
        props.insert("id".to_string(), device_id.to_string());
        props.insert("name".to_string(), device_name.to_string());
        props.insert("os".to_string(), os_kind.to_string());
        props.insert("caps".to_string(), capabilities.to_string());
        props.insert("ver".to_string(), "1".to_string());

        let advertised_ips = enumerate_local_ips();
        let service_res = if advertised_ips.is_empty() {
            ServiceInfo::new(
                MDNS_SERVICE_TYPE,
                &instance_name,
                &host_name,
                "",
                port,
                props,
            )
            .map(|info| info.enable_addr_auto())
        } else {
            ServiceInfo::new(
                MDNS_SERVICE_TYPE,
                &instance_name,
                &host_name,
                advertised_ips.as_slice(),
                port,
                props,
            )
        };

        match service_res {
            Ok(info) => {
                let fullname = info.get_fullname().to_string();
                if let Err(e) = daemon.register(info) {
                    tracing::warn!("mDNS service registration failed: {e}");
                } else {
                    self.registered_fullname = Some(fullname);
                }
            }
            Err(e) => {
                tracing::warn!("invalid mDNS service info: {e}");
            }
        }
    }

    pub fn unadvertise_host(&mut self) {
        if let (Some(daemon), Some(fullname)) = (&self.daemon, self.registered_fullname.take()) {
            let _ = daemon.unregister(&fullname);
        }
    }

    pub fn shutdown(&mut self) {
        self.stop_flag.store(true, Ordering::Relaxed);
        self.unadvertise_host();
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
    }
}

impl Drop for MdnsDiscovery {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn handle_resolved(registry: &DeviceRegistry, local_device_id: &str, info: &ServiceInfo) {
    let props = info.get_properties();
    let device_id = props
        .get_property_val_str("id")
        .map(str::to_string)
        .or_else(|| extract_id_from_fullname(info.get_fullname()))
        .unwrap_or_default();

    if device_id.is_empty() || device_id == local_device_id {
        return;
    }

    let name = props
        .get_property_val_str("name")
        .unwrap_or_else(|| info.get_hostname().trim_end_matches('.'))
        .to_string();
    let os = props
        .get_property_val_str("os")
        .unwrap_or("unknown")
        .to_string();
    let capabilities = props
        .get_property_val_str("caps")
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0);

    let mut dialable_ips: Vec<IpAddr> = info
        .get_addresses()
        .iter()
        .copied()
        .filter(|ip| is_dialable_ip(*ip))
        .collect();
    // Prefer RFC1918 LAN IPv4 first, then other IPv4, then global IPv6, then ULA IPv6.
    dialable_ips.sort_by(|a, b| {
        ip_dial_priority(*a)
            .cmp(&ip_dial_priority(*b))
            .then_with(|| a.to_string().cmp(&b.to_string()))
    });
    dialable_ips.dedup();

    if dialable_ips.is_empty() {
        return;
    }

    let addresses: Vec<String> = dialable_ips.iter().map(|ip| ip.to_string()).collect();

    let connection_kind = if dialable_ips.first().is_some_and(|ip| ip.is_ipv6()) {
        ConnectionKind::Ipv6
    } else {
        ConnectionKind::Lan
    };

    let os_code = match os.to_ascii_lowercase().as_str() {
        "macos" | "darwin" => 1,
        "windows" => 2,
        "android" => 3,
        "ohos" | "harmonyos" => 4,
        "linux" => 5,
        _ => 0,
    };

    registry.upsert(DeviceRecord {
        device_id,
        display_id: String::new(),
        name,
        os,
        os_code,
        addresses,
        port: info.get_port(),
        route_hint: connection_kind,
        online: true,
        trusted: false,
        capabilities: DeviceCapabilities::from_flags(capabilities),
        mac_addrs: Vec::new(),
        rtt_ms: None,
        last_seen_unix_ms: 0,
    });
}

fn extract_id_from_fullname(fullname: &str) -> Option<String> {
    let instance = fullname.split('.').next()?;
    let stripped = instance.strip_prefix("velox-")?;
    if stripped.len() == 9 && stripped.bytes().all(|b| b.is_ascii_digit()) {
        Some(stripped.to_string())
    } else {
        None
    }
}
