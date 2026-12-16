use std::time::{Duration, Instant};

/// Dynamic ABR (Adaptive Bitrate / FPS) + Adaptive RS-FEC parity + Static-Screen Idle VRR controller.
#[derive(Debug, Clone, Copy)]
pub struct AbrConfig {
    pub min_kbps: u32,
    pub max_kbps: u32,
    pub initial_kbps: u32,
    pub desired_fps: u32,
    pub min_fps: u32,
    pub min_fec_ratio: f32,
    pub max_fec_ratio: f32,
    pub idle_vrr_timeout_ms: u64,
    pub idle_vrr_fps: u32,
}

impl Default for AbrConfig {
    fn default() -> Self {
        Self {
            min_kbps: 2_000,
            max_kbps: 150_000,
            initial_kbps: 45_000,
            desired_fps: 120,
            min_fps: 30,
            min_fec_ratio: 0.15,
            max_fec_ratio: 0.45,
            idle_vrr_timeout_ms: 1_500,
            idle_vrr_fps: 10,
        }
    }
}

#[derive(Debug, Clone, Copy, Default)]
pub struct AbrSample {
    pub rtt_ms: f32,
    pub packet_loss_pct: f32,
    pub decode_latency_ms: f32,
    pub unrecoverable_losses: u32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AbrDecision {
    pub target_kbps: u32,
    pub target_fps: u32,
    pub fec_parity_ratio: f32,
    pub idle_vrr_active: bool,
    pub changed: bool,
}

#[derive(Debug, Clone)]
pub struct AbrController {
    config: AbrConfig,
    current_kbps: u32,
    current_fps: u32,
    current_fec_ratio: f32,
    baseline_rtt_ms: f32,
    clean_ticks: u32,
    last_activity_at: Instant,
    idle_vrr_active: bool,
}

impl Default for AbrController {
    fn default() -> Self {
        Self::new(AbrConfig::default())
    }
}

impl AbrController {
    pub fn new(config: AbrConfig) -> Self {
        let initial = config.initial_kbps.clamp(config.min_kbps, config.max_kbps);
        Self {
            config,
            current_kbps: initial,
            current_fps: config.desired_fps.max(config.min_fps),
            current_fec_ratio: 0.25f32.clamp(config.min_fec_ratio, config.max_fec_ratio),
            baseline_rtt_ms: 0.0,
            clean_ticks: 0,
            last_activity_at: Instant::now(),
            idle_vrr_active: false,
        }
    }

    pub fn set_desired_fps(&mut self, fps: u32) {
        self.config.desired_fps = fps.clamp(15, 240);
        self.current_fps = self.config.desired_fps;
        self.idle_vrr_active = false;
        self.last_activity_at = Instant::now();
    }

    pub fn current_fec_ratio(&self) -> f32 {
        self.current_fec_ratio
    }

    pub fn is_idle_vrr_active(&self) -> bool {
        self.idle_vrr_active
    }

    /// Notify Idle VRR detector of visual screen motion or remote user input.
    /// Returns `Some(AbrDecision)` immediately when waking from idle (0ms snap back to full FPS)
    /// or transitioning into 10 Hz power-saving mode after `idle_vrr_timeout_ms`.
    pub fn notify_activity_at(&mut self, has_activity: bool, now: Instant) -> Option<AbrDecision> {
        if has_activity {
            self.last_activity_at = now;
            if self.idle_vrr_active {
                self.idle_vrr_active = false;
                return Some(AbrDecision {
                    target_kbps: self.current_kbps,
                    target_fps: self.current_fps,
                    fec_parity_ratio: self.current_fec_ratio,
                    idle_vrr_active: false,
                    changed: true,
                });
            }
            return None;
        }

        let idle_for = now.saturating_duration_since(self.last_activity_at);
        if !self.idle_vrr_active
            && idle_for >= Duration::from_millis(self.config.idle_vrr_timeout_ms)
        {
            self.idle_vrr_active = true;
            return Some(AbrDecision {
                target_kbps: self.current_kbps,
                target_fps: self.config.idle_vrr_fps.clamp(5, 30),
                fec_parity_ratio: self.current_fec_ratio,
                idle_vrr_active: true,
                changed: true,
            });
        }
        None
    }

    pub fn notify_activity(&mut self, has_activity: bool) -> Option<AbrDecision> {
        self.notify_activity_at(has_activity, Instant::now())
    }

    pub fn evaluate(&mut self, sample: AbrSample) -> AbrDecision {
        if sample.rtt_ms > 0.0 {
            if self.baseline_rtt_ms == 0.0 || sample.rtt_ms < self.baseline_rtt_ms {
                self.baseline_rtt_ms = sample.rtt_ms;
            } else {
                self.baseline_rtt_ms = self.baseline_rtt_ms * 0.99 + sample.rtt_ms * 0.01;
            }
        }

        let prev_kbps = self.current_kbps;
        let prev_fps = self.current_fps;
        let rtt_inflation = if self.baseline_rtt_ms > 0.0 {
            (sample.rtt_ms - self.baseline_rtt_ms).max(0.0)
        } else {
            0.0
        };
        let frame_budget_ms = 1000.0 / (self.current_fps.max(15) as f32);
        let decode_overloaded = sample.decode_latency_ms > frame_budget_ms * 1.15;

        if sample.unrecoverable_losses > 0 || sample.packet_loss_pct >= 5.0 {
            self.clean_ticks = 0;
            self.current_kbps = ((self.current_kbps as f32) * 0.78)
                .round()
                .clamp(self.config.min_kbps as f32, self.config.max_kbps as f32)
                as u32;
            self.current_fec_ratio = (self.current_fec_ratio + 0.08).min(self.config.max_fec_ratio);
            if self.current_kbps <= self.config.min_kbps * 2
                && self.current_fps > self.config.min_fps
            {
                self.current_fps = (self.current_fps * 3 / 4).max(self.config.min_fps);
            }
        } else if sample.packet_loss_pct >= 1.5 || rtt_inflation >= 20.0 || decode_overloaded {
            self.clean_ticks = 0;
            self.current_kbps = ((self.current_kbps as f32) * 0.90)
                .round()
                .clamp(self.config.min_kbps as f32, self.config.max_kbps as f32)
                as u32;
            if sample.packet_loss_pct >= 1.5 {
                self.current_fec_ratio =
                    (self.current_fec_ratio + 0.04).min(self.config.max_fec_ratio);
            }
            if decode_overloaded && self.current_fps > self.config.min_fps {
                self.current_fps = (self.current_fps - 15).max(self.config.min_fps);
            }
        } else if sample.packet_loss_pct < 0.5 && rtt_inflation < 8.0 {
            self.clean_ticks = self.clean_ticks.saturating_add(1);
            if self.clean_ticks >= 2 {
                let inc = ((self.current_kbps as f32) * 0.08).max(2_000.0);
                self.current_kbps = ((self.current_kbps as f32) + inc)
                    .round()
                    .min(self.config.max_kbps as f32) as u32;
                self.current_fec_ratio =
                    (self.current_fec_ratio - 0.02).max(self.config.min_fec_ratio);
                if self.current_fps < self.config.desired_fps && !decode_overloaded {
                    self.current_fps = (self.current_fps + 15).min(self.config.desired_fps);
                }
            }
        }

        let effective_fps = if self.idle_vrr_active {
            self.config.idle_vrr_fps.clamp(5, 30)
        } else {
            self.current_fps
        };
        let changed = self.current_kbps != prev_kbps || self.current_fps != prev_fps;
        AbrDecision {
            target_kbps: self.current_kbps,
            target_fps: effective_fps,
            fec_parity_ratio: self.current_fec_ratio,
            idle_vrr_active: self.idle_vrr_active,
            changed,
        }
    }
}
