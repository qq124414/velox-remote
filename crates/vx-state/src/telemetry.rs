use std::collections::VecDeque;
use std::time::{Duration, Instant};

use parking_lot::Mutex;
use serde::{Deserialize, Serialize};

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ConnectionState {
    Disconnected = 0,
    Connecting = 1,
    ConnectedLan = 2,
    ConnectedIpv6 = 3,
    ConnectedP2p = 4,
    ConnectedRelay = 5,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct TelemetrySnapshot {
    pub connection_state: ConnectionState,
    pub current_fps: f32,
    pub encode_latency_ms: f32,
    pub decode_latency_ms: f32,
    pub network_rtt_ms: f32,
    pub bitrate_mbps: f32,
    pub packet_loss_pct: f32,
    pub fec_recovered_frames: u32,
    pub remote_width: u32,
    pub remote_height: u32,
    pub remote_hz: u32,
    pub active_monitor: u32,
    pub monitor_count: u32,
    pub virtual_display_on: bool,
    pub privacy_blank_on: bool,
    pub yuv444_on: bool,
    pub hdr_on: bool,
    pub file_transfer_progress: f32,
    pub file_transfer_mbps: f32,
    pub host_audio_muted: bool,
    pub mic_passthrough_on: bool,
    pub host_cursor_captured: bool,
    pub connected_clients: u32,
    pub reconnecting: bool,
    pub idle_vrr_active: bool,
}

impl Default for TelemetrySnapshot {
    fn default() -> Self {
        Self {
            connection_state: ConnectionState::Disconnected,
            current_fps: 0.0,
            encode_latency_ms: 0.0,
            decode_latency_ms: 0.0,
            network_rtt_ms: 0.0,
            bitrate_mbps: 0.0,
            packet_loss_pct: 0.0,
            fec_recovered_frames: 0,
            remote_width: 0,
            remote_height: 0,
            remote_hz: 0,
            active_monitor: 0,
            monitor_count: 1,
            virtual_display_on: false,
            privacy_blank_on: false,
            yuv444_on: false,
            hdr_on: false,
            file_transfer_progress: 0.0,
            file_transfer_mbps: 0.0,
            host_audio_muted: false,
            mic_passthrough_on: false,
            host_cursor_captured: false,
            connected_clients: 0,
            reconnecting: false,
            idle_vrr_active: false,
        }
    }
}

struct WindowState {
    window: Duration,
    frames: VecDeque<Instant>,
    bytes: VecDeque<(Instant, usize)>,
    packet_outcomes: VecDeque<(Instant, u32, u32)>, // (ts, rx, lost)
    connection_state: ConnectionState,
    encode_latency_ms: f32,
    decode_latency_ms: f32,
    network_rtt_ms: f32,
    fec_recovered_frames: u32,
    remote_width: u32,
    remote_height: u32,
    remote_hz: u32,
    active_monitor: u32,
    monitor_count: u32,
    virtual_display_on: bool,
    privacy_blank_on: bool,
    yuv444_on: bool,
    hdr_on: bool,
    file_transfer_progress: f32,
    file_transfer_mbps: f32,
    host_audio_muted: bool,
    mic_passthrough_on: bool,
    host_cursor_captured: bool,
    connected_clients: u32,
    reconnecting: bool,
    idle_vrr_active: bool,
}

impl WindowState {
    fn new(window: Duration) -> Self {
        Self {
            window,
            frames: VecDeque::with_capacity(256),
            bytes: VecDeque::with_capacity(512),
            packet_outcomes: VecDeque::with_capacity(128),
            connection_state: ConnectionState::Disconnected,
            encode_latency_ms: 0.0,
            decode_latency_ms: 0.0,
            network_rtt_ms: 0.0,
            fec_recovered_frames: 0,
            remote_width: 0,
            remote_height: 0,
            remote_hz: 0,
            active_monitor: 0,
            monitor_count: 1,
            virtual_display_on: false,
            privacy_blank_on: false,
            yuv444_on: false,
            hdr_on: false,
            file_transfer_progress: 0.0,
            file_transfer_mbps: 0.0,
            host_audio_muted: false,
            mic_passthrough_on: false,
            host_cursor_captured: false,
            connected_clients: 0,
            reconnecting: false,
            idle_vrr_active: false,
        }
    }

    fn prune(&mut self, now: Instant) {
        let cutoff = now.checked_sub(self.window);
        if let Some(cutoff) = cutoff {
            while self.frames.front().is_some_and(|&ts| ts < cutoff) {
                self.frames.pop_front();
            }
            while self.bytes.front().is_some_and(|&(ts, _)| ts < cutoff) {
                self.bytes.pop_front();
            }
            while self
                .packet_outcomes
                .front()
                .is_some_and(|&(ts, _, _)| ts < cutoff)
            {
                self.packet_outcomes.pop_front();
            }
        }
    }
}

/// Real sliding-window telemetry aggregator for FPS, bitrate, RTT, loss, FEC, and display state.
pub struct TelemetryAggregator {
    inner: Mutex<WindowState>,
}

impl Default for TelemetryAggregator {
    fn default() -> Self {
        Self::new(Duration::from_secs(1))
    }
}

impl TelemetryAggregator {
    pub fn new(window: Duration) -> Self {
        Self {
            inner: Mutex::new(WindowState::new(window)),
        }
    }

    pub fn reset_session(&self) {
        let mut s = self.inner.lock();
        s.frames.clear();
        s.bytes.clear();
        s.packet_outcomes.clear();
        s.connection_state = ConnectionState::Disconnected;
        s.encode_latency_ms = 0.0;
        s.decode_latency_ms = 0.0;
        s.network_rtt_ms = 0.0;
        s.fec_recovered_frames = 0;
        s.file_transfer_progress = 0.0;
        s.file_transfer_mbps = 0.0;
        s.host_audio_muted = false;
        s.mic_passthrough_on = false;
        s.host_cursor_captured = false;
        s.connected_clients = 0;
        s.reconnecting = false;
        s.idle_vrr_active = false;
    }

    pub fn set_connection_state(&self, state: ConnectionState) {
        self.inner.lock().connection_state = state;
    }

    pub fn record_video_frame(
        &self,
        bytes: usize,
        width: u32,
        height: u32,
        recovered_by_fec: bool,
    ) {
        self.record_video_frame_at(Instant::now(), bytes, width, height, recovered_by_fec);
    }

    pub fn record_video_frame_at(
        &self,
        now: Instant,
        bytes: usize,
        width: u32,
        height: u32,
        recovered_by_fec: bool,
    ) {
        let mut s = self.inner.lock();
        s.frames.push_back(now);
        s.bytes.push_back((now, bytes));
        if width > 0 && height > 0 {
            s.remote_width = width;
            s.remote_height = height;
        }
        if recovered_by_fec {
            s.fec_recovered_frames = s.fec_recovered_frames.saturating_add(1);
        }
        s.prune(now);
    }

    pub fn record_bytes(&self, bytes: usize) {
        let now = Instant::now();
        let mut s = self.inner.lock();
        s.bytes.push_back((now, bytes));
        s.prune(now);
    }

    pub fn record_rtt_ms(&self, rtt_ms: f32) {
        if !rtt_ms.is_finite() || rtt_ms < 0.0 {
            return;
        }
        let mut s = self.inner.lock();
        s.network_rtt_ms = ewma(s.network_rtt_ms, rtt_ms, 0.25);
    }

    pub fn record_encode_latency_ms(&self, ms: f32) {
        if !ms.is_finite() || ms < 0.0 {
            return;
        }
        let mut s = self.inner.lock();
        s.encode_latency_ms = ewma(s.encode_latency_ms, ms, 0.25);
    }

    pub fn record_decode_latency_ms(&self, ms: f32) {
        if !ms.is_finite() || ms < 0.0 {
            return;
        }
        let mut s = self.inner.lock();
        s.decode_latency_ms = ewma(s.decode_latency_ms, ms, 0.25);
    }

    pub fn record_packet_stats(&self, rx_packets: u32, lost_packets: u32) {
        let now = Instant::now();
        let mut s = self.inner.lock();
        s.packet_outcomes.push_back((now, rx_packets, lost_packets));
        s.prune(now);
    }

    pub fn set_display_config(
        &self,
        monitor_count: u32,
        active_monitor: u32,
        width: u32,
        height: u32,
        hz: u32,
        virtual_display: bool,
        privacy_blank: bool,
        yuv444: bool,
        hdr: bool,
    ) {
        let mut s = self.inner.lock();
        if monitor_count > 0 {
            s.monitor_count = monitor_count;
        }
        s.active_monitor = active_monitor;
        if width > 0 {
            s.remote_width = width;
        }
        if height > 0 {
            s.remote_height = height;
        }
        if hz > 0 {
            s.remote_hz = hz;
        }
        s.virtual_display_on = virtual_display;
        s.privacy_blank_on = privacy_blank;
        s.yuv444_on = yuv444;
        s.hdr_on = hdr;
    }

    pub fn set_monitors(&self, monitor_count: u32, active_monitor: u32) {
        let mut s = self.inner.lock();
        s.monitor_count = monitor_count.max(1);
        s.active_monitor = active_monitor;
    }

    pub fn set_file_transfer(&self, progress: f32, mbps: f32) {
        let mut s = self.inner.lock();
        s.file_transfer_progress = progress.clamp(0.0, 1.0);
        s.file_transfer_mbps = if mbps.is_finite() && mbps >= 0.0 {
            mbps
        } else {
            0.0
        };
    }

    pub fn set_audio_state(&self, host_audio_muted: bool, mic_passthrough_on: bool) {
        let mut s = self.inner.lock();
        s.host_audio_muted = host_audio_muted;
        s.mic_passthrough_on = mic_passthrough_on;
    }

    pub fn set_host_cursor_captured(&self, captured: bool) {
        self.inner.lock().host_cursor_captured = captured;
    }

    pub fn set_connected_clients(&self, count: u32) {
        self.inner.lock().connected_clients = count;
    }

    pub fn set_reconnecting(&self, reconnecting: bool) {
        self.inner.lock().reconnecting = reconnecting;
    }

    pub fn set_idle_vrr_active(&self, active: bool) {
        self.inner.lock().idle_vrr_active = active;
    }

    pub fn snapshot(&self) -> TelemetrySnapshot {
        self.snapshot_at(Instant::now())
    }

    pub fn snapshot_at(&self, now: Instant) -> TelemetrySnapshot {
        let mut s = self.inner.lock();
        s.prune(now);

        let window_secs = s.window.as_secs_f32().max(0.001);
        let current_fps = if s.frames.len() >= 2 {
            let span = s
                .frames
                .back()
                .unwrap()
                .saturating_duration_since(*s.frames.front().unwrap())
                .as_secs_f32();
            if span >= 0.10 {
                ((s.frames.len() - 1) as f32 / span).min(1000.0)
            } else {
                s.frames.len() as f32 / window_secs
            }
        } else {
            s.frames.len() as f32 / window_secs
        };

        let total_bytes: usize = s.bytes.iter().map(|(_, b)| *b).sum();
        let bitrate_mbps = (total_bytes as f32 * 8.0) / (window_secs * 1_000_000.0);

        let (rx_sum, lost_sum) = s
            .packet_outcomes
            .iter()
            .fold((0u64, 0u64), |(rx, lost), &(_, r, l)| {
                (rx + r as u64, lost + l as u64)
            });
        let total_pkts = rx_sum + lost_sum;
        let packet_loss_pct = if total_pkts > 0 {
            (lost_sum as f32 / total_pkts as f32) * 100.0
        } else {
            0.0
        };

        TelemetrySnapshot {
            connection_state: s.connection_state,
            current_fps,
            encode_latency_ms: s.encode_latency_ms,
            decode_latency_ms: s.decode_latency_ms,
            network_rtt_ms: s.network_rtt_ms,
            bitrate_mbps,
            packet_loss_pct,
            fec_recovered_frames: s.fec_recovered_frames,
            remote_width: s.remote_width,
            remote_height: s.remote_height,
            remote_hz: s.remote_hz,
            active_monitor: s.active_monitor,
            monitor_count: s.monitor_count,
            virtual_display_on: s.virtual_display_on,
            privacy_blank_on: s.privacy_blank_on,
            yuv444_on: s.yuv444_on,
            hdr_on: s.hdr_on,
            file_transfer_progress: s.file_transfer_progress,
            file_transfer_mbps: s.file_transfer_mbps,
            host_audio_muted: s.host_audio_muted,
            mic_passthrough_on: s.mic_passthrough_on,
            host_cursor_captured: s.host_cursor_captured,
            connected_clients: s.connected_clients,
            reconnecting: s.reconnecting,
            idle_vrr_active: s.idle_vrr_active,
        }
    }
}

fn ewma(prev: f32, sample: f32, alpha: f32) -> f32 {
    if prev == 0.0 {
        sample
    } else {
        prev * (1.0 - alpha) + sample * alpha
    }
}
