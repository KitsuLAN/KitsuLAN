// SPDX-License-Identifier: AGPL-3.0-or-later
//! Public release downloads only. The WebView never chooses or receives a local path.
use kitsunebi_http::{
    Access, Client, Error, InstallOptions,
    queue::InstallQueue,
    selection::delivery::{
        cost::{Policy, Source},
        *,
    },
};
use serde::Deserialize;
use std::{
    collections::{BTreeMap, HashMap},
    fs::{self, File},
    io::{Read, Write},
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
    active: Mutex<Option<(String, Cancellation)>>,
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

struct Transfer<'a> {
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
    fn run(&self, mut progress: impl FnMut(u64)) -> Result<Receipt, Error> {
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let size = self.size;
        if size == 0 || size > MAX_SIZE || self.dest.try_exists()? {
            return Err(Error::Invalid);
        }
        let folder = self.dest.parent().ok_or(Error::Invalid)?;
        let mut output = tempfile::NamedTempFile::new_in(folder)?;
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
                ranges: &[],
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
                decode_bytes_per_second: 0,
            };
            install = session.plan_install(options, None, Some((id, path)), None, |_, _| {
                !self.cancel.cancelled()
            })?;
            let estimate = install.estimate();
            policy.paid_metadata = estimate.metadata_bytes;
            if estimate.strategy == 2 && estimate.fits != 0 {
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
        let mut written = 0;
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
                output.write_all(bytes)?;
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
        if status.error.is_some()
            || status.delivered != size
            || digest(output.path(), self.cancel)? != (self.root, size)
        {
            return Err(Error::Integrity);
        }
        let patch = report
            .choices
            .last()
            .is_some_and(|q| q.source == Some(Source::Knd1));
        output.as_file().sync_all()?;
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        output
            .persist_noclobber(self.dest)
            .map_err(|e| Error::Io(e.error))?;
        Ok(Receipt { patch, elapsed })
    }
}

fn choose_and_run(
    input: Download,
    slot: String,
    token: Cancellation,
    channel: Channel<u64>,
    state: &Downloads,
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
        text.push_str(if ru {"\nСервер получит хеш выбранной старой копии. Если патч не подходит, файл скачается целиком."}
            else {"\nThe server will receive the hash of the old copy you select. If a patch is unsuitable, the entire file will be downloaded."});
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
    let previous = if input.update {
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
        base: &base,
        root,
        size: input.size,
        previous: previous.as_deref(),
        dest: &dest,
        rate,
        cancel: &token,
    };
    let receipt = task
        .run(|done| {
            if channel.send(done).is_err() {
                token.cancel();
            }
        })
        .map_err(|err| {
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
    if !receipt.patch {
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
    progress: Channel<u64>,
) -> Result<&'static str, &'static str> {
    use tauri::Manager;
    let state = app.state::<Downloads>();
    let token = Cancellation::default();
    {
        let mut active = state.active.lock().unwrap();
        if active.is_some() {
            return Err("busy");
        }
        *active = Some((id, token.clone()));
    }
    let handle = app.clone();
    let result = tauri::async_runtime::spawn_blocking(move || {
        choose_and_run(input, slot, token, progress, &handle.state::<Downloads>())
    })
    .await;
    *state.active.lock().unwrap() = None;
    result.map_err(|_| "failed")?
}

#[tauri::command]
pub(crate) fn cancel_release(state: State<'_, Downloads>, id: String) {
    if let Some((active, token)) = state.active.lock().unwrap().as_ref()
        && *active == id
    {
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
            base: &base,
            root,
            size,
            previous: Some(&old),
            dest: &dest,
            rate: COLD,
            cancel: &cancel,
        };
        if std::env::var("PILOT_MODE").unwrap() == "corrupt" {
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
