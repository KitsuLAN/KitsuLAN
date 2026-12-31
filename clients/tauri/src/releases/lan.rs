// SPDX-License-Identifier: AGPL-3.0-or-later
//! Native, opt-in discovery. Download requests cannot supply trust material.
mod parallel;
pub(crate) mod settings;
use super::{Cancellation, Error, MIB, Partial, Speeds};
use kitsunebi_http::lan::{Browser, PairedNode};
use serde::Deserialize;
use std::{
    net::SocketAddr,
    path::Path,
    sync::Mutex,
    time::{Duration, Instant},
};

#[derive(Deserialize, serde::Serialize, Default)]
#[serde(deny_unknown_fields)]
struct Settings {
    enabled: bool,
    interface: String,
    nodes: Vec<Node>,
}
#[derive(Deserialize, serde::Serialize, Clone, PartialEq, Eq, PartialOrd, Ord)]
#[serde(deny_unknown_fields)]
pub(crate) struct Node {
    host: String,
    address: SocketAddr,
}

struct Peer {
    node: PairedNode,
    address: SocketAddr,
    label: String,
    key: String,
    rate: u64,
}

pub(super) struct Sources<'a> {
    pub meter: Option<&'a super::Meter>,
    speeds: &'a Mutex<Speeds>,
    interface: String,
    paired: Vec<Peer>,
}

impl<'a> Sources<'a> {
    pub fn load(dir: &Path, slot: &str, speeds: &'a Mutex<Speeds>) -> Option<Self> {
        let cfg = Settings::read(dir).ok()?;
        if !cfg.enabled
            || cfg.nodes.len() > 16
            || cfg.interface.len() > 128
            || cfg.interface.is_empty()
            || cfg.interface.chars().any(char::is_control)
        {
            return None;
        }
        let mut paired: Vec<_> = cfg
            .nodes
            .into_iter()
            .filter_map(|n| {
                let ip = n.address.ip();
                if ip.is_unspecified() || ip.is_multicast() {
                    return None;
                }
                let peer = PairedNode::load(dir, &n.host, n.address.port()).ok()?;
                let key = format!(
                    "lan\0{slot}\0{}\0{}\0{}",
                    cfg.interface,
                    peer.url(),
                    n.address
                );
                let rate = speeds.lock().unwrap().rate(&key);
                Some(Peer {
                    label: format!(
                        "{} · {}",
                        peer.url().trim_start_matches("https://"),
                        n.address.ip()
                    ),
                    node: peer,
                    address: n.address,
                    key,
                    rate,
                })
            })
            .collect();
        if paired.is_empty() {
            return None;
        }
        paired.sort_by_key(|peer| std::cmp::Reverse(peer.rate));
        Some(Self {
            meter: None,
            speeds,
            interface: cfg.interface,
            paired,
        })
    }

    #[cfg(test)]
    pub fn simulate_rate(&mut self, rate: u64) {
        self.paired[0].rate = rate;
    }

    pub fn fastest(&self) -> u64 {
        self.capped(self.paired[0].rate)
    }

    fn capped(&self, rate: u64) -> u64 {
        match self.meter.map(|m| m.limits.lan) {
            Some(cap) if cap > 0 => rate.min(cap),
            _ => rate,
        }
    }

    pub fn winning_rate(
        &self,
        mut wins: impl FnMut(u64) -> Result<bool, Error>,
    ) -> Result<Option<u64>, Error> {
        let mut minimum = None;
        for peer in &self.paired {
            if minimum == Some(peer.rate) {
                continue;
            }
            if !wins(self.capped(peer.rate))? {
                break;
            }
            minimum = Some(peer.rate);
        }
        Ok(minimum)
    }

    /// The save dialog discloses the LAN mode before the first network operation.
    pub fn fetch(
        &self,
        cache: &Partial,
        offset: &mut u64,
        root: [u8; 32],
        size: u64,
        cancel: &Cancellation,
        minimum_rate: u64,
        mut progress: impl FnMut(u64) -> bool,
    ) -> Result<bool, Error> {
        if cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let peers = &self.paired[..self.paired.partition_point(|p| p.rate >= minimum_rate)];
        if peers.is_empty() {
            return Ok(false);
        }
        if let Some(m) = self.meter {
            m.phase("discovery");
        }
        let Ok(mut browser) = Browser::start(&[&self.interface]) else {
            return Ok(false);
        };
        let mut tried = [false; 16];
        let mut wait = Duration::from_secs(8);
        let mut gather_until = None;
        loop {
            if cancel.cancelled() || !progress(*offset) {
                return Err(Error::Cancelled);
            }
            let lanes = parallel::LANES.min((size - *offset).div_ceil(MIB) as usize);
            let mut ready = Vec::new();
            for (i, peer) in peers.iter().enumerate() {
                if tried[i] {
                    continue;
                }
                if let Some(session) = browser
                    .candidates()
                    .find_map(|c| peer.node.session(c, peer.address, root, size).ok())
                {
                    ready.push((i, session));
                    if ready.len() == lanes {
                        break;
                    }
                }
            }
            // DNS-SD resolves services individually. Give other sources a short
            // chance to arrive without paying the full discovery timeout.
            let remaining = tried[..peers.len()].iter().filter(|v| !**v).count();
            if !ready.is_empty()
                && (ready.len() == lanes.min(remaining)
                    || wait.is_zero()
                    || Instant::now()
                        >= *gather_until
                            .get_or_insert_with(|| Instant::now() + Duration::from_millis(400)))
            {
                gather_until = None;
                let mut selected = Vec::new();
                let mut readers = Vec::new();
                for (i, session) in ready {
                    tried[i] = true;
                    selected.push(&peers[i]);
                    readers.push(move |range| session.read(range, None));
                }
                if let Some(m) = self.meter {
                    m.phase("lan");
                    for peer in &selected {
                        m.sample("lan", &peer.label, 0, Duration::ZERO, false);
                    }
                }
                let mut out = cache.writer(*offset)?;
                let mut pacing = super::pacing::Pacer::new(self.meter.map_or(0, |m| m.limits.lan));
                let samples = parallel::receive(
                    readers,
                    offset,
                    size,
                    cancel,
                    |index, sample| {
                        if let Some(m) = self.meter {
                            m.sample(
                                "lan",
                                &selected[index].label,
                                sample.bytes,
                                sample.elapsed,
                                sample.failed,
                            );
                        }
                    },
                    |bytes| {
                        pacing.charge(bytes.len() as u64, cancel)?;
                        out.push(bytes)
                    },
                    &mut progress,
                )?;
                out.finish()?;
                if *offset == size {
                    if cancel.cancelled() {
                        return Err(Error::Cancelled);
                    }
                    let mut speeds = self.speeds.lock().unwrap();
                    for (peer, sample) in selected.into_iter().zip(samples) {
                        if !sample.failed {
                            speeds.observe(peer.key.clone(), sample.bytes, sample.elapsed);
                        }
                    }
                    return Ok(true);
                }
                // Failed sessions stay excluded. Try remaining paired nodes
                // starting at the first missing byte of the verified prefix.
                continue;
            }
            if wait.is_zero() || tried[..peers.len()].iter().all(|v| *v) {
                return Ok(false);
            }
            let start = Instant::now();
            if browser.poll(wait.min(Duration::from_millis(150))).is_err() {
                return Ok(false);
            }
            wait = wait.saturating_sub(start.elapsed());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{env, fs, path::PathBuf};

    #[test]
    fn disabled_invalid_or_unpaired_never_start_discovery() {
        let speeds = Mutex::default();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("lan.json");
        assert!(Sources::load(dir.path(), "test", &speeds).is_none());
        let settings = serde_json::json!({"enabled":true,"interface":"lo0","nodes":[{"host":"node.local","address":"127.0.0.1:8000"}]});
        fs::write(&path, settings.to_string()).unwrap();
        assert!(Sources::load(dir.path(), "test", &speeds).is_none());
        fs::write(dir.path().join("node.local-8000.der"), [1]).unwrap();
        assert!(Sources::load(dir.path(), "test", &speeds).is_some());
        for changes in [
            serde_json::json!({"enabled":false}),
            serde_json::json!({"interface":""}),
            serde_json::json!({"unknown":true}),
            serde_json::json!({"nodes":vec![&settings["nodes"][0];17]}),
        ] {
            let mut cfg = settings.clone();
            cfg.as_object_mut()
                .unwrap()
                .extend(changes.as_object().unwrap().clone());
            fs::write(&path, cfg.to_string()).unwrap();
            assert!(Sources::load(dir.path(), "test", &speeds).is_none());
        }
    }

    #[test]
    fn ranking_is_scoped_to_slot_interface_and_address() {
        let dir = tempfile::tempdir().unwrap();
        let speeds = Mutex::new(Speeds::default());
        let mut cfg = Settings {
            enabled: true,
            interface: "test0".into(),
            nodes: vec![],
        };
        for n in 1..=3 {
            let host = format!("node{n}.local");
            fs::write(dir.path().join(format!("{host}-8000.der")), [1]).unwrap();
            cfg.nodes.push(Node {
                host,
                address: format!("127.0.0.{n}:8000").parse().unwrap(),
            });
        }
        let write = |cfg: &Settings| {
            fs::write(
                dir.path().join("lan.json"),
                serde_json::to_vec(cfg).unwrap(),
            )
            .unwrap()
        };
        write(&cfg);
        let load = |slot: &str| Sources::load(dir.path(), slot, &speeds).unwrap();
        let initial = load("a");
        for (peer, mib) in initial.paired.iter().zip([1, 100, 30]) {
            speeds
                .lock()
                .unwrap()
                .observe(peer.key.clone(), mib * MIB, Duration::from_secs(1));
        }
        let ranked = load("a");
        assert_eq!(ranked.fastest(), 100 * MIB);
        assert_eq!(
            ranked.winning_rate(|r| Ok(r >= 20 * MIB)).unwrap(),
            Some(30 * MIB)
        );
        assert_eq!(ranked.winning_rate(|r| Ok(r > 100 * MIB)).unwrap(), None);
        assert_eq!(load("b").fastest(), super::super::COLD);
        cfg.nodes[1].address = "127.0.0.4:8000".parse().unwrap();
        write(&cfg);
        assert_eq!(load("a").fastest(), 30 * MIB);
        cfg.interface = "test1".into();
        write(&cfg);
        assert_eq!(load("a").fastest(), super::super::COLD);
    }

    #[test]
    #[ignore = "tools/mirror-pilot/routed/lan_test.exs"]
    fn loopback() {
        let dir = PathBuf::from(env::var_os("KL_LAN_DIR").unwrap());
        let speeds = Mutex::default();
        let mode = env::var("KL_LAN_CASE").unwrap();
        settings::exercise(&dir, &mode);
        if mode == "unpaired" {
            assert!(Sources::load(&dir, "test", &speeds).is_none());
            return;
        }
        let meter = super::super::Meter::default();
        let mut sources = Sources::load(&dir, "test", &speeds).unwrap();
        sources.meter = Some(&meter);
        let data = fs::read(dir.join("expected")).unwrap();
        let size = data.len() as u64;
        let root = *blake3::hash(&data).as_bytes();
        let cache = Partial::open(&dir, "test", "https://example.invalid", root, size).unwrap();
        let cancel = Cancellation::default();
        let mut offset = 0;
        let dest = dir.join("result");
        if mode == "parallel" {
            let mut last = 0;
            assert!(
                sources
                    .fetch(&cache, &mut offset, root, size, &cancel, 0, |n| {
                        assert!(n >= last);
                        last = n;
                        true
                    })
                    .unwrap()
            );
            assert_eq!(last, size);
            cache.publish(&dest, &cancel, root, size).unwrap();
            assert_eq!(fs::read(&dest).unwrap(), data);
            fs::remove_file(dest).unwrap();
            assert_eq!(speeds.lock().unwrap().0.len(), 1);
            let report = serde_json::to_value(meter.snapshot()).unwrap();
            let rows = report["sources"].as_array().unwrap();
            assert_eq!(rows.len(), 2);
            assert_eq!(rows.iter().filter(|r| r["failed"] == true).count(), 1);
            assert_eq!(
                rows.iter()
                    .map(|r| r["bytes"].as_u64().unwrap())
                    .sum::<u64>(),
                size
            );
            return;
        }
        if mode != "success" {
            assert!(
                !sources
                    .fetch(&cache, &mut offset, root, size, &cancel, 0, |_| true)
                    .unwrap()
            );
            assert_eq!(offset, 0);
            assert!(!dest.exists());
            return;
        }
        assert!(matches!(
            sources.fetch(&cache, &mut offset, root, size, &cancel, 0, |n| n < MIB),
            Err(Error::Cancelled)
        ));
        offset = cache.prefix(size, &cancel).unwrap();
        assert_eq!(offset, MIB);
        assert!(
            sources
                .fetch(&cache, &mut offset, root, size, &cancel, 0, |n| n >= MIB)
                .unwrap()
        );
        cache.publish(&dest, &cancel, root, size).unwrap();
        assert_eq!(fs::read(&dest).unwrap(), data);
        fs::remove_file(dest).unwrap();
    }
}
