// SPDX-License-Identifier: AGPL-3.0-or-later
use super::{Browser, Duration, Instant, Node, PairedNode, Path, Settings};
use kitsunebi_http::lan::ScopedIp;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeSet,
    fs,
    io::{ErrorKind, Read},
    net::{SocketAddr, SocketAddrV6},
    sync::Mutex,
};
use tauri::Manager;

type Result<T> = std::result::Result<T, &'static str>;
static EDIT: Mutex<()> = Mutex::new(());

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Action {
    Read,
    Configure { enabled: bool, interface: String },
    Scan,
    Pair { node: Node, pin: String },
    Remove { node: Node },
}

#[derive(Serialize)]
pub(crate) struct View {
    settings: Settings,
    interfaces: Vec<String>,
    found: Vec<Node>,
}

impl Node {
    fn card(&self, dir: &Path) -> Result<std::path::PathBuf> {
        let host = self.host.trim_end_matches('.').to_ascii_lowercase();
        let label = host.strip_suffix(".local").ok_or("invalid")?;
        if label.is_empty()
            || label.len() > 63
            || !label
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-')
            || self.address.port() == 0
        {
            return Err("invalid");
        }
        Ok(dir.join(format!("{host}-{}.der", self.address.port())))
    }
}

impl Settings {
    pub(super) fn read(dir: &Path) -> Result<Self> {
        let file = match fs::File::open(dir.join("lan.json")) {
            Ok(f) => f,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Self::default()),
            Err(_) => return Err("storage"),
        };
        let mut bytes = Vec::new();
        file.take(16385)
            .read_to_end(&mut bytes)
            .map_err(|_| "storage")?;
        if bytes.len() > 16384 {
            return Err("invalid");
        }
        serde_json::from_slice(&bytes).map_err(|_| "invalid")
    }

    fn save(&self, dir: &Path) -> Result<()> {
        fs::create_dir_all(dir).map_err(|_| "storage")?;
        let mut tmp = tempfile::NamedTempFile::new_in(dir).map_err(|_| "storage")?;
        serde_json::to_writer_pretty(&mut tmp, self).map_err(|_| "storage")?;
        tmp.as_file().sync_all().map_err(|_| "storage")?;
        tmp.persist(dir.join("lan.json")).map_err(|_| "storage")?;
        Ok(())
    }

    fn scan(&self) -> Result<Vec<Node>> {
        if !self.enabled {
            return Err("disabled");
        }
        let mut browser = Browser::start(&[&self.interface]).map_err(|_| "network")?;
        let end = Instant::now() + Duration::from_secs(4);
        while Instant::now() < end {
            browser
                .poll(end.saturating_duration_since(Instant::now()))
                .map_err(|_| "network")?;
        }
        let mut found = BTreeSet::new();
        for candidate in browser.candidates() {
            let url = url::Url::parse(&candidate.url).map_err(|_| "network")?;
            let host = url.host_str().ok_or("network")?;
            let port = url.port_or_known_default().ok_or("network")?;
            for ip in &candidate.addresses {
                let address = match ip {
                    ScopedIp::V4(v) => SocketAddr::new((*v.addr()).into(), port),
                    ScopedIp::V6(v) => SocketAddrV6::new(
                        *v.addr(),
                        port,
                        0,
                        if v.addr().is_unicast_link_local() {
                            v.scope_id().index
                        } else {
                            0
                        },
                    )
                    .into(),
                    _ => continue,
                };
                if !address.ip().is_multicast() && !address.ip().is_unspecified() {
                    found.insert(Node {
                        host: host.to_owned(),
                        address,
                    });
                }
                if found.len() >= 128 {
                    break;
                }
            }
            if found.len() >= 128 {
                break;
            }
        }
        Ok(found.into_iter().collect())
    }

    fn enroll(&mut self, dir: &Path, node: Node, card: &Path, pin: &str) -> Result<()> {
        if !self.enabled {
            return Err("disabled");
        }
        if self.nodes.len() >= 16 {
            return Err("limit");
        }
        let path = node.card(dir)?;
        if path.try_exists().map_err(|_| "storage")? || self.nodes.contains(&node) {
            return Err("exists");
        }
        PairedNode::pair(dir, &node.host, node.address.port(), card, pin)
            .map_err(|_| "certificate")?;
        self.nodes.push(node);
        if let Err(e) = self.save(dir) {
            self.nodes.pop();
            let _ = fs::remove_file(path);
            return Err(e);
        }
        Ok(())
    }

    fn forget(&mut self, dir: &Path, node: &Node) -> Result<()> {
        if !self.nodes.contains(node) {
            return Err("invalid");
        }
        let path = node.card(dir)?;
        self.nodes.retain(|n| n != node);
        if !self.nodes.iter().any(|n| n.card(dir).as_ref() == Ok(&path)) {
            match fs::remove_file(path) {
                Ok(()) => (),
                Err(e) if e.kind() == ErrorKind::NotFound => (),
                Err(_) => return Err("storage"),
            }
        }
        self.save(dir)
    }
}

#[tauri::command]
pub(crate) async fn release_lan(app: tauri::AppHandle, action: Action) -> Result<View> {
    let dir = app
        .path()
        .app_config_dir()
        .map_err(|_| "storage")?
        .join("release-lan");
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = EDIT.try_lock().map_err(|_| "busy")?;
        let mut settings = Settings::read(&dir)?;
        let interfaces: Vec<_> = if_addrs::get_if_addrs()
            .unwrap_or_default()
            .into_iter()
            .filter(|i| !i.is_loopback())
            .map(|i| i.name)
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect();
        let mut found = Vec::new();
        match action {
            Action::Read => (),
            Action::Configure { enabled, interface } => {
                if enabled && !interfaces.contains(&interface) {
                    return Err("network");
                }
                if interfaces.contains(&interface) {
                    settings.interface = interface;
                }
                settings.enabled = enabled;
                settings.save(&dir)?;
            }
            Action::Scan => found = settings.scan()?,
            Action::Pair { node, pin } => {
                let card = rfd::FileDialog::new()
                    .set_title("Kitsunebi · card.der")
                    .add_filter("DER", &["der"])
                    .pick_file()
                    .ok_or("cancelled")?;
                settings.enroll(&dir, node, &card, &pin)?;
            }
            Action::Remove { node } => settings.forget(&dir, &node)?,
        }
        Ok(View {
            settings,
            interfaces,
            found,
        })
    })
    .await
    .map_err(|_| "storage")?
}

#[cfg(test)]
pub(super) fn exercise(dir: &Path, mode: &str) {
    use std::env;
    let mut cfg = Settings::read(dir).unwrap();
    let expected = cfg.nodes[0].clone();
    if mode == "success" {
        cfg.nodes.clear();
        cfg.enabled = false;
        cfg.save(dir).unwrap();
        assert!(cfg.scan().is_err());
        cfg.enabled = true;
        cfg.save(dir).unwrap();
        let found = cfg.scan().unwrap();
        assert!(found.contains(&expected));
        let path = std::path::PathBuf::from(env::var_os("KL_LAN_CARD").unwrap());
        let pin = env::var("KL_LAN_PIN").unwrap();
        assert_eq!(
            cfg.enroll(dir, expected.clone(), &path, &"0".repeat(64)),
            Err("certificate")
        );
        assert!(Settings::read(dir).unwrap().nodes.is_empty());
        cfg.enroll(dir, expected.clone(), &path, &pin).unwrap();
        assert_eq!(
            cfg.enroll(dir, expected.clone(), &path, &pin),
            Err("exists")
        );
        assert!(Settings::read(dir).unwrap().nodes.contains(&expected));
    } else if mode == "unpaired" {
        cfg.forget(dir, &expected).unwrap();
        assert!(Settings::read(dir).unwrap().nodes.is_empty());
        assert!(!expected.card(dir).unwrap().exists());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn settings_preserve_other_addresses_and_reject_invalid_configs() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let mut cfg = Settings::read(dir).unwrap();
        assert!(!cfg.enabled);
        let a = Node {
            host: "demo.local".into(),
            address: "127.0.0.1:8000".parse().unwrap(),
        };
        let mut b = a.clone();
        b.address = "127.0.0.2:8000".parse().unwrap();
        cfg.nodes = vec![a.clone(), b.clone()];
        let path = a.card(dir).unwrap();
        fs::write(&path, [1]).unwrap();
        cfg.forget(dir, &a).unwrap();
        assert!(path.exists());
        cfg.forget(dir, &b).unwrap();
        assert!(!path.exists());
        b.host = "../demo.local".into();
        assert!(b.card(dir).is_err());
        fs::write(dir.join("lan.json"), "{").unwrap();
        assert!(Settings::read(dir).is_err());
    }
}
