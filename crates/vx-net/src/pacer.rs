use std::time::{Duration, Instant};

use bytes::Bytes;

/// Microsecond burst-shaping video shard pacer configuration.
#[derive(Debug, Clone, Copy)]
pub struct PacerConfig {
    /// Target frame rate (e.g., 60, 120, 170).
    pub target_fps: u32,
    /// Fraction of the frame interval used to pace shards (e.g., 0.65 prevents frame overlap).
    pub budget_fraction: f32,
    /// Minimum spacing between consecutive datagrams in microseconds.
    pub min_spacing_us: u64,
    /// Maximum total pacing window for a single frame in microseconds.
    pub max_spread_us: u64,
}

impl Default for PacerConfig {
    fn default() -> Self {
        Self {
            target_fps: 120,
            budget_fraction: 0.65,
            min_spacing_us: 35,
            max_spread_us: 6000,
        }
    }
}

/// Microsecond-resolution burst shaper that spreads RS-FEC video datagrams evenly across the
/// frame budget instead of dumping micro-bursts into router queues.
#[derive(Debug, Clone)]
pub struct FramePacer {
    config: PacerConfig,
}

impl Default for FramePacer {
    fn default() -> Self {
        Self::new(PacerConfig::default())
    }
}

impl FramePacer {
    pub fn new(config: PacerConfig) -> Self {
        Self { config }
    }

    pub fn set_target_fps(&mut self, fps: u32) {
        self.config.target_fps = fps.clamp(15, 360);
    }

    pub fn config(&self) -> PacerConfig {
        self.config
    }

    /// Compute exact per-shard transmit offsets relative to frame send start (`t = 0`).
    pub fn compute_schedule(&self, shard_count: usize) -> Vec<Duration> {
        if shard_count <= 1 {
            return vec![Duration::ZERO; shard_count];
        }

        let fps = self.config.target_fps.max(15) as f64;
        let frame_interval_us = 1_000_000.0 / fps;
        let budget_us = (frame_interval_us * self.config.budget_fraction.clamp(0.1, 0.9) as f64)
            .min(self.config.max_spread_us as f64);

        let intervals = (shard_count - 1) as f64;
        let step_us = (budget_us / intervals).max(self.config.min_spacing_us as f64);
        // Never exceed 85% of the frame interval even on very large keyframes.
        let capped_step_us = (step_us).min((frame_interval_us * 0.85) / intervals);

        (0..shard_count)
            .map(|i| Duration::from_micros((i as f64 * capped_step_us).round() as u64))
            .collect()
    }

    /// Pace a batch of shards asynchronously, invoking `send_fn` at each target offset.
    pub async fn pace_send<F, E>(&self, shards: &[Bytes], mut send_fn: F) -> Result<(), E>
    where
        F: FnMut(Bytes) -> Result<(), E>,
    {
        let schedule = self.compute_schedule(shards.len());
        let start = Instant::now();

        for (shard, offset) in shards.iter().zip(schedule) {
            if !offset.is_zero() {
                wait_until(start + offset).await;
            }
            send_fn(shard.clone())?;
        }
        Ok(())
    }
}

async fn wait_until(deadline: Instant) {
    loop {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let rem = deadline - now;
        if rem > Duration::from_millis(2) {
            tokio::time::sleep(rem - Duration::from_millis(1)).await;
        } else if rem > Duration::from_micros(200) {
            tokio::task::yield_now().await;
        } else {
            std::hint::spin_loop();
        }
    }
}
