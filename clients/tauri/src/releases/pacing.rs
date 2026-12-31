// SPDX-License-Identifier: AGPL-3.0-or-later
//! Pace payload at SDK block boundaries. Accumulate elapsed time, not one
//! sleep per block: time spent receiving and verifying is already paid.
use super::{Cancellation, Error};
use std::time::{Duration, Instant};

#[derive(Default, serde::Deserialize)]
pub(crate) struct Limits {
    pub origin: u64,
    pub lan: u64,
}
impl Limits {
    pub fn origin_rate(&self, estimate: u64) -> u64 {
        if self.origin == 0 {
            estimate
        } else {
            estimate.min(self.origin)
        }
    }
}

pub(super) struct Pacer {
    start: Instant,
    bytes: u64,
    per_second: u64,
}

impl Pacer {
    pub fn new(per_second: u64) -> Self {
        Self {
            start: Instant::now(),
            bytes: 0,
            per_second,
        }
    }

    fn delay(&self, elapsed: Duration) -> Duration {
        if self.per_second == 0 {
            return Duration::ZERO;
        }
        Duration::from_secs_f64(self.bytes as f64 / self.per_second as f64).saturating_sub(elapsed)
    }

    pub fn charge(&mut self, n: u64, cancel: &Cancellation) -> Result<(), Error> {
        self.bytes += n;
        loop {
            if cancel.cancelled() {
                return Err(Error::Cancelled);
            }
            let left = self.delay(self.start.elapsed());
            if left.is_zero() {
                return Ok(());
            }
            std::thread::sleep(left.min(Duration::from_millis(50)));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn charge_counts_elapsed_time_and_observes_cancellation() {
        let mut p = Pacer::new(1024);
        p.bytes = 2048;
        assert_eq!(
            p.delay(Duration::from_millis(1250)),
            Duration::from_millis(750)
        );
        assert!(p.delay(Duration::from_secs(3)).is_zero());
        let cancel = Cancellation::default();
        Pacer::new(0).charge(100_000, &cancel).unwrap();
        cancel.cancel();
        assert!(matches!(p.charge(1, &cancel), Err(Error::Cancelled)));
    }
}
