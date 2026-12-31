// SPDX-License-Identifier: AGPL-3.0-or-later
//! Public release downloads only. The WebView never chooses or receives a local path.
mod partial;
use kitsunebi_http::{
    Access, Client, Error, InstallOptions,
    queue::InstallQueue,
    selection::delivery::{
        cost::{Policy, Source},
        *,
    },
};
use partial::Partial;
use serde::Deserialize;
use std::{
    collections::{BTreeMap, HashMap},
    fs::{self, File},
    io::Read,
    path::Path,
    sync::Mutex,
    time::{Duration, Instant},
};
use tauri::{State, ipc::Channel};
use url::Url;

const MIB: u64 = 1 << 20;
const MAX_SIZE: u64 = 16 * 1024 * MIB;
const MEMORY: u64 = 64 * MIB;
const COLD: u64 = 12_500_000;
const TTL: Duration = Duration::from_secs(900);

#[derive(Default)]
struct Speeds(HashMap<String, (Instant, u64)>);

impl Speeds {
    fn rate(&self, key: &str) -> u64 {
        self.0
            .get(key)
            .filter(|(at, _)| at.elapsed() < TTL)
            .map_or(COLD, |v| v.1)
    }
    // Estimate effective verified delivery, excluding dialogs, planning and final hash.
    // Tiny patches measure local reconstruction more than network throughput.
    fn observe(&mut self, key: String, bytes: u64, elapsed: Duration) {
        if bytes < MIB || elapsed.is_zero() {
            return;
        }
        let sample =
            ((bytes as f64 / elapsed.as_secs_f64()) as u64).clamp(64 * 1024, 4 * 1024 * MIB);
        self.0.retain(|_, (at, _)| at.elapsed() < TTL);
        if self.0.len() >= 32 && !self.0.contains_key(&key) {
            let oldest = self.0.iter().min_by_key(|(_, v)| v.0).unwrap().0.clone();
            self.0.remove(&oldest);
        }
        let rate = self
            .0
            .get(&key)
            .map_or(sample, |(_, old)| (old * 3 + sample) / 4);
        self.0.insert(key, (Instant::now(), rate));
    }
}

#[derive(Default)]
pub(crate) struct Downloads {
    active: Mutex<Option<(String, Cancellation, Cancellation)>>,
    speeds: Mutex<Speeds>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Download {
    base: String,
    hash: String,
    size: u64,
    name: String,
    update: bool,
    ru: bool,
}

fn endpoint(base: &str) -> Result<String, Error> {
    let url = Url::parse(base).map_err(|_| Error::Invalid)?;
    if base.len() > 2048
        || base.contains(['@', '\\', '?', '#'])
        || url.host().is_none()
        || !matches!(url.scheme(), "http" | "https")
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(Error::Invalid);
    }
    let base = url.as_str().trim_end_matches('/').to_owned();
    Client::new(&base)?; // Only HTTPS or HTTP on loopback. Redirects disabled by SDK.
    Ok(base)
}

fn digest(path: &Path, cancel: &Cancellation) -> Result<([u8; 32], u64), Error> {
    let meta = fs::symlink_metadata(path)?;
    if !meta.is_file() || meta.len() > MAX_SIZE {
        return Err(Error::Invalid);
    }
    let mut file = File::open(path)?.take(meta.len() + 1);
    let mut hash = blake3::Hasher::new();
    let mut buf = vec![0; MIB as usize];
    let mut read = 0;
    loop {
        if cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
        read += n as u64;
    }
    if read != meta.len() {
        return Err(Error::Stale);
    }
    Ok((*hash.finalize().as_bytes(), read))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct History {
    release: String,
    path: String,
    manifests: Vec<String>,
}

impl History {
    fn intermediates(
        &self,
        client: &Client,
        installed: [u8; 32],
        target: [u8; 32],
        cancel: &Cancellation,
    ) -> Result<Vec<([u8; 32], u64)>, Error> {
        if self.manifests.len() > 6 || self.path.len() > 4096 || self.release.len() > 256 {
            return Err(Error::Invalid);
        }
        let mut versions = Vec::new();
        for hex in &self.manifests {
            if cancel.cancelled() {
                return Err(Error::Cancelled);
            }
            let root = blake3::Hash::from_hex(hex).map_err(|_| Error::Invalid)?;
            // The same public endpoint as the target, with no redirects or tokens.
            let manifest = match client.manifest(*root.as_bytes()) {
                Ok(m) => m,
                Err(Error::Status(404 | 405 | 501)) => continue,
                Err(e) => return Err(e),
            };
            if manifest.name != self.release {
                continue;
            }
            let Some(file) = manifest.files.iter().find(|f| f.path == self.path) else {
                continue;
            };
            if file.blake3 == installed {
                break;
            }
            if file.blake3 != target
                && file.size > 0
                && file.size <= MAX_SIZE
                && !versions.iter().any(|&(hash, _)| hash == file.blake3)
            {
                versions.push((file.blake3, file.size));
            }
        }
        versions.reverse();
        Ok(versions)
    }
}

struct Transfer<'a> {
    history: Option<&'a History>,
    base: &'a str,
    root: [u8; 32],
    size: u64,
    previous: Option<&'a Path>,
    dest: &'a Path,
    rate: u64,
    cancel: &'a Cancellation,
}

struct Receipt {
    patch: bool,
    elapsed: Duration,
}

impl Transfer<'_> {
    #[cfg(test)]
    fn run(&self, progress: impl FnMut(u64)) -> Result<Receipt, Error> {
        let dir = tempfile::tempdir()?;
        let cache = Partial::open(dir.path(), "test", self.base, self.root, self.size)?;
        self.transfer(&cache, 0, progress)
    }

    // Losing the WebView interrupts the transfer, but unlike an explicit
    // cancel it must leave the last verified checkpoint available.
    fn download(
        &self,
        cache: &Partial,
        offset: u64,
        preserve: &Cancellation,
        mut progress: impl FnMut(u64) -> bool,
    ) -> Result<Receipt, Error> {
        let result = self.transfer(cache, offset, |done| {
            if !progress(done) {
                preserve.cancel();
                self.cancel.cancel();
            }
        });
        if result.is_err() && self.cancel.cancelled() && !preserve.cancelled() {
            cache.clear()?;
        }
        result
    }

    fn transfer(
        &self,
        cache: &Partial,
        offset: u64,
        mut progress: impl FnMut(u64),
    ) -> Result<Receipt, Error> {
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let size = self.size;
        if size == 0 || size > MAX_SIZE || self.dest.try_exists()? {
            return Err(Error::Invalid);
        }
        let folder = self.dest.parent().ok_or(Error::Invalid)?;
        let mut output = cache.writer(offset)?;
        if offset > 0 {
            progress(offset);
        }
        let scratch = tempfile::tempdir_in(folder)?;
        let client = Client::new(self.base)?;
        let session = client.blob(self.root, size, Access::Public)?.session(0)?;
        let target = Target {
            root: self.root,
            size,
            scope: [0; 32],
            representation: 0,
        };
        let revision = Revision {
            snapshot: self.root,
            installation: 1,
            generation: 0,
        };
        let queue = InstallQueue::new(1, MEMORY, 0)?;
        let exec = Executor::new(&queue, revision, [(target, &session)])?;
        let prefix = [Verified {
            target,
            offset: 0,
            len: offset,
        }];
        let plan = plan(
            revision,
            &[Request {
                target,
                consumer: 0,
                offset: 0,
                len: size,
                rank: 0,
                required: true,
            }],
            Coverage {
                revision,
                ranges: if offset > 0 { &prefix } else { &[] },
            },
        )?;
        let mut policy = Policy {
            network_bps: self.rate,
            disk_bps: 500 * MIB,
            decode_bps: 400 * MIB,
            verify_bps: 1000 * MIB,
            latency_us: 500,
            seek_us: 100,
            network_budget: 2 * size + MIB,
            buffer_budget: MEMORY,
            temporary_budget: 2 * size + MIB,
            paid_metadata: 0,
            knr1: false,
            bridge_budget: 0,
        };
        let mut inputs = Vec::new();
        let install;
        if let Some(path) = self.previous {
            let id = digest(path, self.cancel)?;
            if id == (self.root, size) {
                return Err(Error::Stale);
            }
            let options = InstallOptions {
                network_budget: policy.network_budget,
                disk_budget: policy.temporary_budget,
                memory_budget: MEMORY,
                tree_bytes: 0,
                bytes_per_second: self.rate,
                latency_us: policy.latency_us,
                decode_bytes_per_second: policy.decode_bps,
            };
            let versions = match self.history {
                Some(history) => history.intermediates(&client, id.0, self.root, self.cancel)?,
                None => Vec::new(),
            };
            let active = |_, _| !self.cancel.cancelled();
            install = if versions.is_empty() {
                session.plan_install(options, None, Some((id, path)), None, active)?
            } else {
                let journal = cache.journal(revision.installation, id, &versions)?;
                session
                    .plan_chain_resumable(&journal, target, options, id, path, &versions, active)?
            };
            let estimate = install.estimate();
            policy.paid_metadata = estimate.metadata_bytes;
            if matches!(estimate.strategy, 2 | 5) && estimate.fits != 0 {
                inputs.push(RouteInput::Install {
                    plan: &install,
                    scratch: scratch.path(),
                    disk_read: id.1,
                    seeks: 1,
                });
            }
        }
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let mut report = RoutedReport::default();
        let mut written = offset;
        let mut last = Instant::now();
        let started = Instant::now();
        exec.execute_routed(
            &plan,
            Routing {
                target,
                policy,
                inputs: &inputs,
                max_replans: 1,
            },
            &BTreeMap::from([(0, self.cancel.clone())]),
            &mut report,
            |_, slice, bytes| {
                if slice.offset != written {
                    return Err(Error::Integrity);
                }
                output.push(bytes)?;
                written += bytes.len() as u64;
                if last.elapsed() >= Duration::from_millis(150) || written == size {
                    progress(written);
                    last = Instant::now();
                }
                Ok(())
            },
        )?;
        let elapsed = started.elapsed();
        let status = report.delivery.consumers.get(&0).ok_or(Error::Integrity)?;
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        if status.error.is_some() || status.delivered != size - offset || written != size {
            return Err(Error::Integrity);
        }
        let patch = report
            .choices
            .last()
            .is_some_and(|q| q.source == Some(Source::Knd1));
        output.finish()?;
        cache.publish(self.dest, self.cancel, self.root, size)?;
        Ok(Receipt { patch, elapsed })
    }
}

fn choose_and_run(
    input: Download,
    history: Option<History>,
    slot: String,
    token: Cancellation,
    preserve: Cancellation,
    channel: Channel<u64>,
    state: &Downloads,
    dir: &Path,
) -> Result<&'static str, &'static str> {
    let base = endpoint(&input.base).map_err(|_| "invalid")?;
    let root = *blake3::Hash::from_hex(&input.hash)
        .map_err(|_| "invalid")?
        .as_bytes();
    if input.size == 0 || input.size > MAX_SIZE {
        return Err("invalid");
    }
    let ru = input.ru;
    let host = Url::parse(&base).unwrap().origin().ascii_serialization();
    let mut text = if ru {
        format!(
            "Прямое соединение с {host} без прокси. Размер файла — {} байт.",
            input.size
        )
    } else {
        format!(
            "Direct connection to {host} without a proxy. File size: {} bytes.",
            input.size
        )
    };
    if input.update {
        text.push_str(if ru {"\nСервер получит хеш выбранной копии и запросы предыдущих версий. Клиент сравнит патчи и полную загрузку."}
            else {"\nThe server will receive the hash of the selected copy and requests for earlier versions. The client will compare patches and a full download."});
    }
    if rfd::MessageDialog::new()
        .set_title("KitsuLAN")
        .set_description(text)
        .set_buttons(rfd::MessageButtons::OkCancel)
        .show()
        != rfd::MessageDialogResult::Ok
        || token.cancelled()
    {
        return Err("cancelled");
    }
    let cache = Partial::open(dir, &slot, &base, root, input.size).map_err(|_| "failed")?;
    let mut offset = match cache.prefix(input.size, &token) {
        Ok(n) => n,
        Err(Error::Cancelled) => {
            if !preserve.cancelled() {
                cache.clear().map_err(|_| "failed")?;
            }
            return Err("cancelled");
        }
        Err(_) => return Err("failed"),
    };
    let saved_chain = input.update && offset == 0 && cache.has_chain().map_err(|_| "failed")?;
    if offset > 0 || saved_chain {
        let (resume, restart, cancel) = if ru {
            ("Продолжить", "Начать заново", "Отмена")
        } else {
            ("Resume", "Start over", "Cancel")
        };
        let answer = rfd::MessageDialog::new()
            .set_title("KitsuLAN")
            .set_description(if saved_chain {
                if ru {
                    "Найдена промежуточная версия. Выберите ту же исходную копию. Клиент проверит сохранённые данные и заново выберет маршрут.".to_string()
                } else {
                    "An intermediate version was found. Select the same original file to verify the checkpoint and plan the remaining download.".to_string()
                }
            } else if ru {
                format!(
                    "Проверено {offset} из {} байт. Можно скачать остаток без выбора старой копии.",
                    input.size
                )
            } else {
                format!(
                    "{offset} of {} bytes verified. Resume without selecting the old copy?",
                    input.size
                )
            })
            .set_buttons(rfd::MessageButtons::YesNoCancelCustom(
                resume.into(),
                restart.into(),
                cancel.into(),
            ))
            .show();
        use rfd::MessageDialogResult::*;
        if answer == No || answer == Custom(restart.into()) {
            cache.clear().map_err(|_| "failed")?;
            offset = 0;
        } else if answer != Yes && answer != Custom(resume.into()) {
            return Err("cancelled");
        }
    }
    let previous = if input.update && offset == 0 {
        Some(
            rfd::FileDialog::new()
                .set_title(if ru {
                    "Выберите старую копию"
                } else {
                    "Select previous copy"
                })
                .pick_file()
                .ok_or("cancelled")?,
        )
    } else {
        None
    };
    if token.cancelled() {
        return Err("cancelled");
    }
    let name = if input.name.is_empty()
        || input.name.len() > 200
        || input.name.starts_with('.')
        || input.name.contains(['/', '\\', ':'])
        || input
            .name
            .chars()
            .any(|c| c.is_control() || matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
    {
        "release.bin"
    } else {
        &input.name
    };
    let dest = rfd::FileDialog::new()
        .set_title(if ru {
            "Сохранить под новым именем"
        } else {
            "Save as a new file"
        })
        .set_file_name(name)
        .save_file()
        .ok_or("cancelled")?;
    if dest.try_exists().map_err(|_| "failed")? {
        return Err("exists");
    }
    let key = format!("{slot}\0{base}");
    let rate = state.speeds.lock().unwrap().rate(&key);
    let task = Transfer {
        history: history.as_ref(),
        base: &base,
        root,
        size: input.size,
        previous: previous.as_deref(),
        dest: &dest,
        rate,
        cancel: &token,
    };
    let result = task.download(&cache, offset, &preserve, |done| channel.send(done).is_ok());
    let receipt = result.map_err(|err| {
        if token.cancelled() {
            "cancelled"
        } else {
            match err {
                Error::Stale => "stale",
                Error::Integrity => "integrity",
                _ => "failed",
            }
        }
    })?;
    if !receipt.patch && offset == 0 {
        state
            .speeds
            .lock()
            .unwrap()
            .observe(key, input.size, receipt.elapsed);
    }
    Ok(if receipt.patch { "patch" } else { "full" })
}

#[tauri::command]
pub(crate) async fn download_release(
    app: tauri::AppHandle,
    id: String,
    slot: String,
    input: Download,
    history: Option<History>,
    progress: Channel<u64>,
) -> Result<&'static str, &'static str> {
    use tauri::Manager;
    let state = app.state::<Downloads>();
    let token = Cancellation::default();
    let preserve = Cancellation::default();
    {
        let mut active = state.active.lock().unwrap();
        if active.is_some() {
            return Err("busy");
        }
        *active = Some((id, token.clone(), preserve.clone()));
    }
    let handle = app.clone();
    let result = tauri::async_runtime::spawn_blocking(move || {
        let dir = handle
            .path()
            .app_cache_dir()
            .map_err(|_| "failed")?
            .join("public-releases-v1");
        choose_and_run(
            input,
            history,
            slot,
            token,
            preserve,
            progress,
            &handle.state::<Downloads>(),
            &dir,
        )
    })
    .await;
    *state.active.lock().unwrap() = None;
    result.map_err(|_| "failed")?
}

#[tauri::command]
pub(crate) fn cancel_release(state: State<'_, Downloads>, id: String, keep_partial: Option<bool>) {
    if let Some((active, token, preserve)) = state.active.lock().unwrap().as_ref()
        && *active == id
    {
        if keep_partial == Some(true) && !token.cancelled() {
            preserve.cancel();
        }
        token.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn speeds_are_local_bounded_and_expire() {
        let mut speeds = Speeds::default();
        speeds.observe("a".into(), MIB - 1, Duration::from_secs(1));
        assert_eq!(speeds.rate("a"), COLD);
        speeds.observe("a".into(), MIB, Duration::from_secs(1));
        speeds.observe("a".into(), 5 * MIB, Duration::from_secs(1));
        assert_eq!(speeds.rate("a"), 2 * MIB);
        assert_eq!(speeds.rate("b"), COLD);
        speeds.0.get_mut("a").unwrap().0 -= TTL;
        assert_eq!(speeds.rate("a"), COLD);
        for id in 0..40 {
            speeds.observe(id.to_string(), MIB, Duration::from_secs(1));
        }
        assert_eq!(speeds.0.len(), 32);
    }

    #[test]
    fn public_endpoints_only() {
        for bad in [
            "file:///tmp/test",
            "http://example.org",
            "https://a@b",
            "https://a/?key=1",
            "https://a/#token",
        ] {
            assert!(endpoint(bad).is_err());
        }
        assert_eq!(
            endpoint("https://example.org/files/").unwrap(),
            "https://example.org/files"
        );
        assert!(endpoint("http://127.0.0.1:8080").is_ok());
    }

    #[test]
    #[ignore = "tools/mirror-pilot/routed/run.py --tauri"]
    fn public_node() {
        let base = endpoint(&std::env::var("PILOT_BASE").unwrap()).unwrap();
        let dir = std::env::var("PILOT_DIR").unwrap();
        let old = Path::new(&dir).join("old");
        let new = Path::new(&dir).join("new");
        let temp = tempfile::tempdir().unwrap();
        let dest = temp.path().join("saved");
        let cancel = Cancellation::default();
        let (root, size) = digest(&new, &cancel).unwrap();
        let mut task = Transfer {
            history: None,
            base: &base,
            root,
            size,
            previous: Some(&old),
            dest: &dest,
            rate: COLD,
            cancel: &cancel,
        };
        let preserve = Cancellation::default();
        let mode = std::env::var("PILOT_MODE").unwrap();
        if mode.starts_with("chain") {
            let third = Path::new(&dir).join("third");
            let initial = digest(&old, &cancel).unwrap();
            (task.root, task.size) = digest(&third, &cancel).unwrap();
            let history = History {
                release: "pilot".into(),
                path: if mode == "chain-other-path" {
                    "other/map.pak"
                } else {
                    "mods/map.pak"
                }
                .into(),
                manifests: vec![fs::read_to_string(Path::new(&dir).join("manifest")).unwrap()],
            };
            task.history = Some(&history);
            let cache = Partial::open(
                &Path::new(&dir).join("checkpoints"),
                "pilot",
                &base,
                task.root,
                task.size,
            )
            .unwrap();
            assert_eq!(
                cache.has_chain().unwrap(),
                matches!(
                    mode.as_str(),
                    "chain-resume" | "chain-damaged" | "chain-restart" | "chain-cancel"
                )
            );
            if mode == "chain-restart" {
                cache.clear().unwrap();
            }
            if mode == "chain-cancel" {
                cancel.cancel();
            }
            let result = task.download(&cache, 0, &preserve, |_| true);
            if mode == "chain-cancel" {
                assert!(matches!(result, Err(Error::Cancelled)));
                assert!(!cache.has_chain().unwrap());
                assert!(!dest.exists());
            } else if mode == "chain-corrupt" {
                assert!(result.is_err());
                assert!(cache.has_chain().unwrap());
                assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 0);
            } else {
                assert_eq!(result.unwrap().patch, mode != "chain-other-path");
                assert!(!cache.has_chain().unwrap());
                assert_eq!(fs::read(&dest).unwrap(), fs::read(third).unwrap());
            }
            assert_eq!(initial, digest(&old, &Cancellation::default()).unwrap());
            return;
        }
        if matches!(mode.as_str(), "interrupt" | "resume" | "cancel") {
            task.previous = None;
            let cache = Partial::open(&Path::new(&dir).join("restart"), "pilot", &base, root, size)
                .unwrap();
            let offset = cache.prefix(size, &cancel).unwrap();
            if mode == "resume" {
                assert!(offset >= MIB);
                let mut first = None;
                task.download(&cache, offset, &preserve, |done| {
                    first.get_or_insert(done);
                    true
                })
                .unwrap();
                assert_eq!(first, Some(offset));
                assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
                assert_eq!(cache.prefix(size, &cancel).unwrap(), 0);
            } else {
                assert_eq!(offset, 0);
                let result = task.download(&cache, offset, &preserve, |done| {
                    if done < 4 * MIB {
                        return true;
                    }
                    if mode == "interrupt" {
                        preserve.cancel();
                    }
                    cancel.cancel();
                    true
                });
                assert!(result.is_err() && cancel.cancelled() && !dest.exists());
                let saved = cache.prefix(size, &Cancellation::default()).unwrap();
                if mode == "interrupt" {
                    assert!(saved >= 4 * MIB)
                } else {
                    assert_eq!(saved, 0)
                }
                fs::write(Path::new(&dir).join("saved-length"), saved.to_string()).unwrap();
            }
            return;
        }
        if mode == "corrupt" {
            assert!(task.run(|_| {}).is_err());
            assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 0);
            return;
        }
        let mut last = 0;
        assert!(
            task.run(|done| {
                assert!(done > last);
                last = done;
            })
            .unwrap()
            .patch
        );
        assert_eq!(last, size);
        assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
        assert!(task.run(|_| {}).is_err());
        fs::remove_file(&dest).unwrap();
        // On a very fast link the same old file should lose to Verified.
        task.rate = 500 * MIB;
        assert!(!task.run(|_| {}).unwrap().patch);
        assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
        fs::remove_file(&dest).unwrap();
        task.previous = None;
        assert!(!task.run(|_| {}).unwrap().patch);
        assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
        fs::remove_file(&dest).unwrap();
        assert!(matches!(
            task.run(|_| cancel.cancel()),
            Err(Error::Cancelled)
        ));
        assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 0);
    }
}
