// SPDX-License-Identifier: AGPL-3.0-or-later
//! Native shell only. Never include a path, account key, full URL or credentials.
use serde::Serialize;
use std::{
    cell::RefCell,
    time::{Duration, Instant},
};
use tauri::ipc::Channel;

#[derive(Clone, Default, Serialize)]
pub(crate) struct Snapshot {
    phase: &'static str,
    sources: Vec<Source>,
    charged: Option<u64>,
}

#[derive(Clone, Serialize)]
struct Source {
    kind: &'static str,
    label: String,
    bytes: u64,
    bps: u64,
    failed: bool,
}

#[derive(Default)]
pub(super) struct Meter {
    pub limits: super::pacing::Limits,
    state: RefCell<Snapshot>,
    last: RefCell<Option<Instant>>,
    channel: Option<Channel<Snapshot>>,
}

impl Meter {
    pub fn new(channel: Channel<Snapshot>, limits: super::pacing::Limits) -> Self {
        Self {
            channel: Some(channel),
            limits,
            ..Default::default()
        }
    }

    pub fn snapshot(&self) -> Snapshot {
        self.state.borrow().clone()
    }

    pub fn phase(&self, phase: &'static str) {
        self.state.borrow_mut().phase = phase;
        self.emit(true);
    }

    fn emit(&self, force: bool) {
        if let Some(channel) = &self.channel {
            let mut last = self.last.borrow_mut();
            if force || last.is_none_or(|t| t.elapsed() >= Duration::from_millis(150)) {
                let _ = channel.send(self.snapshot());
                *last = Some(Instant::now());
            }
        }
    }

    pub fn sample(
        &self,
        kind: &'static str,
        label: &str,
        bytes: u64,
        elapsed: Duration,
        failed: bool,
    ) {
        let bps = if elapsed.is_zero() {
            0
        } else {
            (bytes as f64 / elapsed.as_secs_f64()) as u64
        };
        let mut state = self.state.borrow_mut();
        let entry = Source {
            kind,
            label: label.to_owned(),
            bytes,
            bps,
            failed,
        };
        let mut force = failed;
        if let Some(prior) = state
            .sources
            .iter_mut()
            .find(|s| s.kind == kind && s.label == label)
        {
            *prior = entry;
        } else {
            state.sources.push(entry);
            force = true;
        }
        drop(state);
        self.emit(force);
    }

    pub fn patch(&self, charged: u64) {
        self.state.borrow_mut().charged = Some(charged);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sources_are_independent_and_snapshots_do_not_change() {
        let m = Meter::default();
        m.sample("lan", "a", 1024, Duration::from_millis(500), false);
        let before = m.snapshot();
        m.sample("lan", "b", 4096, Duration::from_secs(1), false);
        m.sample("lan", "a", 1024, Duration::from_secs(1), true);
        assert_eq!(before.sources[0].bps, 2048);
        assert!(!before.sources[0].failed);
        let after = m.snapshot();
        assert_eq!(after.sources.len(), 2);
        assert!(after.sources[0].failed);
        assert_eq!(after.sources[1].bps, 4096);
    }
}
