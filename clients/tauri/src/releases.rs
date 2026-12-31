// SPDX-License-Identifier: AGPL-3.0-or-later
//! Public release downloads only. The WebView never chooses or receives a local path.
pub(crate) mod lan;
mod meter;
use meter::{Meter, Snapshot};
mod pacing;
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
    path::{Path, PathBuf},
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
    active: Mutex<Option<Active>>,
    paused: Mutex<HashMap<String, Paused>>,
    speeds: Mutex<Speeds>,
}

struct Active {
    id: String,
    token: Cancellation,
    preserve: Cancellation,
    pause: Cancellation,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Permission {
    LanOnly,
    LanFirst,
    Origin,
    Compare,
}

struct Selection {
    permission: Permission,
    dest: PathBuf,
    previous: Option<PathBuf>,
}

struct Paused {
    slot: String,
    input: Download,
    history: Option<History>,
    selection: Selection,
    cache: Partial,
}

#[derive(Deserialize, PartialEq, Eq)]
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

#[derive(Deserialize, PartialEq, Eq)]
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
    meter: &'a Meter,
    local: Option<&'a lan::Sources<'a>>,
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
    origin_bytes: u64,
    patch: bool,
    elapsed: Duration,
}

impl Receipt {
    fn local() -> Self {
        Self {
            patch: false,
            origin_bytes: 0,
            elapsed: Duration::ZERO,
        }
    }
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
        self.meter.phase("planning");
        let mut attempted = false;
        let result = self.routed(cache, offset, &mut progress, &mut attempted);
        // Only a transport outage allows a second source. Do not mask integrity,
        // authorization or disk failures, and never retry a failed LAN pass.
        if let Some(local) = self.local
            && !attempted
            && !self.cancel.cancelled()
            && matches!(result, Err(Error::Transport | Error::Status(500..=599)))
        {
            let mut prefix = cache.prefix(self.size, self.cancel)?;
            if local.fetch(
                cache,
                &mut prefix,
                self.root,
                self.size,
                self.cancel,
                0,
                |done| {
                    progress(done);
                    !self.cancel.cancelled()
                },
            )? {
                self.meter.phase("verify");
                cache.publish(self.dest, self.cancel, self.root, self.size)?;
                return Ok(Receipt::local());
            }
        }
        result
    }

    fn routed(
        &self,
        cache: &Partial,
        offset: u64,
        progress: &mut impl FnMut(u64),
        attempted: &mut bool,
    ) -> Result<Receipt, Error> {
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let size = self.size;
        if size == 0 || size > MAX_SIZE || self.dest.try_exists()? {
            return Err(Error::Invalid);
        }
        let folder = self.dest.parent().ok_or(Error::Invalid)?;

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
        let remaining = |offset: u64| {
            let prefix = [Verified {
                target,
                offset: 0,
                len: offset,
            }];
            plan(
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
            )
        };
        let mut plan = remaining(offset)?;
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
        let mut route = Routing {
            target,
            policy,
            inputs: &inputs,
            max_replans: 1,
        };
        let mut offset = offset;
        let preview = if self.local.is_some() || !inputs.is_empty() {
            Some(exec.preview_routed(&plan, &route)?)
        } else {
            None
        };
        let mut planned_patch = preview
            .as_ref()
            .and_then(|p| p.best())
            .is_some_and(|q| q.source == Some(Source::Knd1));
        if let (Some(local), Some(origin)) = (self.local, preview) {
            let minimum = local.winning_rate(|rate| {
                let lan = plan.compare_routes(
                    target,
                    Policy {
                        network_bps: rate,
                        ..policy
                    },
                    &[],
                )?;
                Ok(prefer_lan(&lan, &origin))
            })?;
            if let Some(minimum) = minimum {
                *attempted = true;
                let before = offset;
                let complete = local.fetch(
                    cache,
                    &mut offset,
                    self.root,
                    size,
                    self.cancel,
                    minimum,
                    |done| {
                        progress(done);
                        !self.cancel.cancelled()
                    },
                )?;
                if complete {
                    self.meter.phase("verify");
                    cache.publish(self.dest, self.cancel, self.root, size)?;
                    return Ok(Receipt::local());
                }
                if offset != before {
                    // A partial LAN transfer supersedes a whole-object patch.
                    plan = remaining(offset)?;
                    route.inputs = &[];
                    planned_patch = false;
                }
            }
        }
        if self.cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let mut output = cache.writer(offset)?;
        let mut report = RoutedReport::default();
        let mut written = offset;
        let mut last = Instant::now();
        let origin = Url::parse(self.base)
            .map_err(|_| Error::Invalid)?
            .origin()
            .ascii_serialization();
        let kind = if planned_patch { "patch" } else { "origin" };
        self.meter.phase(kind);
        self.meter.sample(kind, &origin, 0, Duration::ZERO, false);
        let started = Instant::now();
        let mut pacing = pacing::Pacer::new(self.meter.limits.origin);
        let mut charged = 0;
        let execution = exec.execute_routed(
            &plan,
            route,
            &BTreeMap::from([(0, self.cancel.clone())]),
            &mut report,
            |_, slice, bytes| {
                if slice.offset != written {
                    return Err(Error::Integrity);
                }
                // KND1 can produce gigabytes from a small body. Only charge
                // network reads here; reconcile the patch cost after execution.
                if self.meter.limits.origin != 0 {
                    let total = if planned_patch {
                        session.stats().response_bytes
                    } else {
                        written - offset + bytes.len() as u64
                    };
                    pacing.charge(total.saturating_sub(charged), self.cancel)?;
                    charged = total;
                }
                output.push(bytes)?;
                written += bytes.len() as u64;
                if last.elapsed() >= Duration::from_millis(150) || written == size {
                    self.meter
                        .sample(kind, &origin, written - offset, started.elapsed(), false);
                    progress(written);
                    last = Instant::now();
                }
                Ok(())
            },
        );
        if planned_patch && execution.is_ok() && self.meter.limits.origin != 0 {
            pacing.charge(report.charged.saturating_sub(charged), self.cancel)?;
        }
        let elapsed = started.elapsed();
        self.meter
            .sample(kind, &origin, written - offset, elapsed, execution.is_err());
        execution?;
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
        if patch {
            self.meter.patch(report.charged);
        }
        self.meter.phase("verify");
        output.finish()?;
        cache.publish(self.dest, self.cancel, self.root, size)?;
        Ok(Receipt {
            patch,
            elapsed,
            origin_bytes: size - offset,
        })
    }
}

fn prefer_lan(local: &cost::Comparison, origin: &cost::Comparison) -> bool {
    match (local.best(), origin.best()) {
        (Some(l), Some(o)) => (l.total_us, l.required_network) <= (o.total_us, o.required_network),
        (Some(_), None) => true,
        _ => false,
    }
}

fn confirm_origin(
    input: &Download,
    base: &str,
    update: bool,
    offer_local: bool,
    token: &Cancellation,
) -> Result<bool, &'static str> {
    let ru = input.ru;
    let host = Url::parse(base).unwrap().origin().ascii_serialization();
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
    if update {
        text.push_str(if ru {"\nСервер получит хеш выбранной копии и запросы предыдущих версий. Клиент сравнит патчи и полную загрузку."}
            else {"\nThe server will receive the hash of the selected copy and requests for earlier versions. The client will compare patches and a full download."});
    }
    let (yes, no, cancel) = if ru {
        ("Разрешить", "Только LAN", "Отмена")
    } else {
        ("Allow", "LAN only", "Cancel")
    };
    let buttons = if offer_local {
        text.push_str(if ru {"\nРазрешить сравнение с LAN? При выборе «Только LAN» клиент запросит полный файл или остаток у сопряжённых узлов без обращения к серверу релиза."}else{"\nAllow comparison with LAN? LAN only requests the full file or remaining bytes from paired nodes without contacting the release server."});
        rfd::MessageButtons::YesNoCancelCustom(yes.into(), no.into(), cancel.into())
    } else {
        rfd::MessageButtons::OkCancel
    };
    let answer = rfd::MessageDialog::new()
        .set_title("KitsuLAN")
        .set_description(text)
        .set_buttons(buttons)
        .show();
    use rfd::MessageDialogResult::*;
    if token.cancelled() {
        return Err("cancelled");
    }
    if offer_local && (answer == No || answer == Custom(no.into())) {
        return Result::Ok(false);
    }
    if answer == Ok || answer == Yes || answer == Custom(yes.into()) {
        return Result::Ok(true);
    }
    Err("cancelled")
}

fn choose_dest(input: &Download, local: bool) -> Result<std::path::PathBuf, &'static str> {
    let ru = input.ru;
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
        .set_title(if local && ru {
            "LAN · Узел может увидеть ваш IP и хеш файла. Сохранить как"
        } else if local {
            "LAN · Node may see your IP and file hash. Save as"
        } else if ru {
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
    Ok(dest)
}

fn choose_and_run(
    config: Option<std::path::PathBuf>,
    input: Download,
    history: Option<History>,
    slot: String,
    token: Cancellation,
    preserve: Cancellation,
    id: String,
    resume: bool,
    pause: Cancellation,
    channel: Channel<u64>,
    meter: &Meter,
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
    let key = format!("{slot}\0{base}");
    let rate = meter
        .limits
        .origin_rate(state.speeds.lock().unwrap().rate(&key));
    let mut local = config
        .as_deref()
        .and_then(|dir| lan::Sources::load(dir, &slot, &state.speeds));
    if let Some(sources) = &mut local {
        sources.meter = Some(meter);
    }
    let (cache, mut saved) = {
        let mut jobs = state.paused.lock().unwrap();
        if resume {
            let job = jobs.get(&id).ok_or("stale")?;
            if job.input != input || job.slot != slot || job.history != history {
                return Err("invalid");
            }
            let job = jobs.remove(&id).unwrap();
            (job.cache, Some(job.selection))
        } else {
            if jobs.len() >= 32 || jobs.contains_key(&id) {
                return Err("busy");
            }
            let cache = match jobs.values().next() {
                None => Partial::open(dir, &slot, &base, root, input.size).map_err(|_| "failed")?,
                Some(job) => job.cache.sibling(dir, &slot, &base, root, input.size),
            };
            if jobs.values().any(|job| job.cache.same_file(&cache)) {
                return Err("busy");
            }
            (cache, None)
        }
    };
    let permission = saved.as_ref().map(|s| s.permission);
    if local.is_none() {
        match permission {
            Some(Permission::LanOnly) => return Err("failed"),
            Some(Permission::Origin | Permission::Compare) => (),
            _ => {
                confirm_origin(&input, &base, input.update, false, &token)?;
            }
        }
    }
    if saved
        .as_ref()
        .is_some_and(|s| s.dest.try_exists().unwrap_or(true))
    {
        return Err("exists");
    }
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
    let mut saved_chain = input.update && offset == 0 && cache.has_chain().map_err(|_| "failed")?;
    if !resume && (offset > 0 || saved_chain) {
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
            saved_chain = false;
        } else if answer != Yes && answer != Custom(resume.into()) {
            return Err("cancelled");
        }
    }
    let mut local_dest = saved.as_mut().map(|s| std::mem::take(&mut s.dest));
    if resume && channel.send(offset).is_err() {
        return Err("cancelled");
    }
    let mut compare = None;
    if let Some(sources) = local
        .as_ref()
        .filter(|_| permission != Some(Permission::Origin))
    {
        let update = input.update && offset == 0;
        // A full download with identical remaining bytes needs no external probe.
        let fast_local = permission == Some(Permission::LanFirst)
            || (permission.is_none() && !update && sources.fastest() >= rate);
        let allowed = if let Some(p) = permission {
            p == Permission::Compare
        } else if fast_local {
            false
        } else {
            confirm_origin(&input, &base, update, !saved_chain, &token)?
        };
        if allowed {
            if !saved_chain {
                compare = Some(sources);
            }
        } else {
            let dest = match local_dest.take() {
                Some(path) => path,
                None => choose_dest(&input, true)?,
            };
            let result = sources
                .fetch(
                    &cache,
                    &mut offset,
                    root,
                    input.size,
                    &token,
                    if fast_local { rate } else { 0 },
                    |done| {
                        if channel.send(done).is_err() {
                            preserve.cancel();
                            token.cancel();
                            return false;
                        }
                        true
                    },
                )
                .and_then(|complete| {
                    if complete {
                        meter.phase("verify");
                        cache.publish(&dest, &token, root, input.size)?;
                    }
                    Ok(complete)
                });
            if matches!(result, Ok(true)) {
                return Ok("full");
            }
            if token.cancelled() {
                if pause.cancelled() {
                    let selection = Selection {
                        dest,
                        previous: None,
                        permission: if fast_local {
                            Permission::LanFirst
                        } else {
                            Permission::LanOnly
                        },
                    };
                    state.paused.lock().unwrap().insert(
                        id,
                        Paused {
                            slot,
                            input,
                            history,
                            selection,
                            cache,
                        },
                    );
                    return Err("paused");
                }
                if !preserve.cancelled() {
                    cache.clear().map_err(|_| "failed")?;
                }
                return Err("cancelled");
            }
            result.map_err(|e| {
                if matches!(e, Error::Integrity) {
                    "integrity"
                } else {
                    "failed"
                }
            })?;
            if !fast_local {
                return Err("failed");
            }
            if confirm_origin(&input, &base, false, false, &token).is_err() {
                if !preserve.cancelled() {
                    cache.clear().map_err(|_| "failed")?;
                }
                return Err("cancelled");
            }
            local_dest = Some(dest);
        }
    }
    let previous = if resume {
        saved.and_then(|s| s.previous).filter(|_| offset == 0)
    } else if input.update && offset == 0 {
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
    let dest = match local_dest {
        Some(path) => path,
        None => choose_dest(&input, compare.is_some())?,
    };
    let task = Transfer {
        meter,
        local: compare,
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
    if result.is_err() && pause.cancelled() {
        let selection = Selection {
            dest,
            previous,
            permission: if compare.is_some() {
                Permission::Compare
            } else {
                Permission::Origin
            },
        };
        state.paused.lock().unwrap().insert(
            id,
            Paused {
                slot,
                input,
                history,
                selection,
                cache,
            },
        );
        return Err("paused");
    }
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
    if meter.limits.origin == 0 && !receipt.patch && receipt.origin_bytes > 0 {
        state
            .speeds
            .lock()
            .unwrap()
            .observe(key, receipt.origin_bytes, receipt.elapsed);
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
    details: Channel<Snapshot>,
    resume: Option<bool>,
    limits: Option<pacing::Limits>,
) -> Result<(&'static str, Snapshot), &'static str> {
    use tauri::Manager;
    let state = app.state::<Downloads>();
    let token = Cancellation::default();
    let preserve = Cancellation::default();
    let pause = Cancellation::default();
    {
        let mut active = state.active.lock().unwrap();
        if active.is_some() {
            return Err("busy");
        }
        *active = Some(Active {
            id: id.clone(),
            token: token.clone(),
            preserve: preserve.clone(),
            pause: pause.clone(),
        });
    }
    let handle = app.clone();
    let result = tauri::async_runtime::spawn_blocking(move || {
        let dir = handle
            .path()
            .app_cache_dir()
            .map_err(|_| "failed")?
            .join("public-releases-v1");
        let meter = Meter::new(details, limits.unwrap_or_default());
        let result = choose_and_run(
            handle
                .path()
                .app_config_dir()
                .ok()
                .map(|dir| dir.join("release-lan")),
            input,
            history,
            slot,
            token,
            preserve,
            id,
            resume.unwrap_or(false),
            pause,
            progress,
            &meter,
            &handle.state::<Downloads>(),
            &dir,
        )?;
        Ok((result, meter.snapshot()))
    })
    .await;
    *state.active.lock().unwrap() = None;
    result.map_err(|_| "failed")?
}

// Serialize maintenance with the start of a transfer, including native
// dialogs. A paused transfer still owns its checkpoint and the shared lease.
fn inspect_cache(
    state: &Downloads,
    dir: &Path,
    slot: &str,
    input: &Download,
    clear: bool,
) -> Result<u64, &'static str> {
    let base = endpoint(&input.base).map_err(|_| "invalid")?;
    let root = *blake3::Hash::from_hex(&input.hash)
        .map_err(|_| "invalid")?
        .as_bytes();
    if input.size == 0 || input.size > MAX_SIZE {
        return Err("invalid");
    }
    let active = state.active.lock().unwrap();
    if active.is_some() {
        return Err("busy");
    }
    let paused = state.paused.lock().unwrap();
    let cache = match paused.values().next() {
        Some(job) => job.cache.sibling(dir, slot, &base, root, input.size),
        None => Partial::open(dir, slot, &base, root, input.size).map_err(|_| "busy")?,
    };
    if paused.values().any(|job| job.cache.same_file(&cache)) {
        return Err("busy");
    }
    let bytes = cache.bytes().map_err(|_| "failed")?;
    if clear {
        cache.clear().map_err(|_| "failed")?;
        return Ok(0);
    }
    Ok(bytes)
}

#[derive(Deserialize)]
pub(crate) struct Protected {
    slot: String,
    base: String,
    hash: String,
    size: u64,
}

#[tauri::command]
pub(crate) async fn release_cache_budget(
    app: tauri::AppHandle,
    protected: Vec<Protected>,
    limit: u64,
    trim: bool,
) -> Result<u64, &'static str> {
    use tauri::Manager;
    if protected.len() > 32 {
        return Err("invalid");
    }
    tauri::async_runtime::spawn_blocking(move || {
        let dir = app
            .path()
            .app_cache_dir()
            .map_err(|_| "failed")?
            .join("public-releases-v1");
        let state = app.state::<Downloads>();
        let active = state.active.lock().unwrap();
        if active.is_some() {
            return Err("busy");
        }
        let paused = state.paused.lock().unwrap();
        let lease = match paused.values().next() {
            Some(job) => job.cache.sibling(&dir, "", "", [0; 32], 0),
            None => Partial::open(&dir, "", "", [0; 32], 0).map_err(|_| "busy")?,
        };
        let mut queued = Vec::new();
        for key in protected {
            let base = endpoint(&key.base).map_err(|_| "invalid")?;
            let root = *blake3::Hash::from_hex(&key.hash)
                .map_err(|_| "invalid")?
                .as_bytes();
            queued.push(lease.sibling(&dir, &key.slot, &base, root, key.size));
        }
        let pins: Vec<_> = paused
            .values()
            .map(|job| &job.cache)
            .chain(queued.iter())
            .collect();
        lease
            .maintain(&dir, &pins, limit, trim)
            .map_err(|_| "failed")
    })
    .await
    .map_err(|_| "failed")?
}

#[tauri::command]
pub(crate) async fn release_cache(
    app: tauri::AppHandle,
    slot: String,
    input: Download,
    clear: bool,
) -> Result<u64, &'static str> {
    use tauri::Manager;
    tauri::async_runtime::spawn_blocking(move || {
        let dir = app
            .path()
            .app_cache_dir()
            .map_err(|_| "failed")?
            .join("public-releases-v1");
        inspect_cache(&app.state::<Downloads>(), &dir, &slot, &input, clear)
    })
    .await
    .map_err(|_| "failed")?
}

#[tauri::command]
pub(crate) fn cancel_release(
    state: State<'_, Downloads>,
    id: String,
    keep_partial: Option<bool>,
    pause: Option<bool>,
) -> Result<(), &'static str> {
    control(&state, id, keep_partial, pause)
}

fn control(
    state: &Downloads,
    id: String,
    keep_partial: Option<bool>,
    pause: Option<bool>,
) -> Result<(), &'static str> {
    let mut jobs = state.paused.lock().unwrap();
    if let Some(job) = jobs.get(&id) {
        if pause == Some(true) {
            return Ok(());
        }
        if keep_partial != Some(true) {
            job.cache.clear().map_err(|_| "failed")?;
        }
        jobs.remove(&id);
        return Ok(());
    }
    drop(jobs);
    if let Some(active) = state.active.lock().unwrap().as_ref()
        && active.id == id
    {
        if !active.token.cancelled() {
            if pause == Some(true) {
                active.pause.cancel();
            }
            if keep_partial == Some(true) || pause == Some(true) {
                active.preserve.cancel();
            }
            active.token.cancel();
        }
        return Ok(());
    }
    Err("stale")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maintenance_respects_cache_lease_and_slot_and_never_touches_output() {
        let dir = tempfile::tempdir().unwrap();
        let state = Downloads::default();
        let file = Download {
            hash: "01".repeat(32),
            size: 3,
            base: "https://example.test".into(),
            name: "saved".into(),
            update: false,
            ru: false,
        };
        let saved = dir.path().join("saved");
        fs::write(&saved, b"saved").unwrap();
        let cache = Partial::open(dir.path(), "a", &file.base, [1; 32], 3).unwrap();
        cache.writer(0).unwrap().push(b"abc").unwrap();
        let inspect = |slot, clear| inspect_cache(&state, dir.path(), slot, &file, clear);
        assert_eq!(inspect("a", true), Err("busy"));
        drop(cache);
        assert_eq!(inspect("b", true), Ok(0));
        assert!(inspect("a", false).unwrap() >= 3);
        assert_eq!(inspect("a", true), Ok(0));
        assert_eq!(inspect("a", false), Ok(0));
        assert_eq!(fs::read(saved).unwrap(), b"saved");
    }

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
        let mode = std::env::var("PILOT_MODE").unwrap();
        let mut meter = Meter::default();
        if mode == "rate" || mode == "lan-rate" {
            meter.limits.origin = 4 * MIB;
            meter.limits.lan = 4 * MIB;
        }
        let mut task = Transfer {
            meter: &meter,
            local: None,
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
        if mode == "rate" {
            task.previous = None;
            let started = Instant::now();
            let receipt = task.run(|_| {}).unwrap();
            assert!(started.elapsed() >= Duration::from_secs(4));
            assert_eq!(receipt.origin_bytes, size);
            assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
            return;
        }
        if mode == "queue" {
            use std::sync::Arc;
            let state = Arc::new(Downloads::default());
            let folder = temp.path().join("queue");
            let input = || Download {
                base: base.clone(),
                hash: blake3::Hash::from(root).to_hex().to_string(),
                size,
                name: "demo".into(),
                update: false,
                ru: false,
            };
            let cache = Partial::open(&folder, "pilot", &base, root, size).unwrap();
            let seed = |id: &str, cache: Partial, output: PathBuf| {
                state.paused.lock().unwrap().insert(
                    id.into(),
                    Paused {
                        slot: "pilot".into(),
                        input: input(),
                        history: None,
                        cache,
                        selection: Selection {
                            permission: Permission::Origin,
                            dest: output,
                            previous: None,
                        },
                    },
                );
            };
            // Simulate the native file chooser without passing any path through IPC.
            seed("first", cache, dest.clone());
            let run = |id: &str, slot: &str, interrupt: bool| {
                let token = Cancellation::default();
                let keep = Cancellation::default();
                let pause = Cancellation::default();
                *state.active.lock().unwrap() = Some(Active {
                    id: id.into(),
                    token: token.clone(),
                    preserve: keep.clone(),
                    pause: pause.clone(),
                });
                let signals = state.clone();
                let job = id.to_string();
                let progress = Channel::new(move |message| {
                    if let tauri::ipc::InvokeResponseBody::Json(n) = message
                        && interrupt
                        && n.parse::<u64>().unwrap() >= 4 * MIB
                    {
                        control(&signals, job.clone(), None, Some(true)).unwrap();
                    }
                    Ok(())
                });
                let result = choose_and_run(
                    None,
                    input(),
                    None,
                    slot.into(),
                    token,
                    keep,
                    id.into(),
                    true,
                    pause,
                    progress,
                    &meter,
                    &state,
                    &folder,
                );
                *state.active.lock().unwrap() = None;
                result
            };
            assert_eq!(run("first", "other", false), Err("invalid"));
            assert_eq!(run("first", "pilot", true), Err("paused"));
            assert!(!dest.exists());
            let (prefix, other) = {
                let jobs = state.paused.lock().unwrap();
                let cache = &jobs["first"].cache;
                (
                    cache.prefix(size, &cancel).unwrap(),
                    cache.sibling(&folder, "pilot", &base, [7; 32], size),
                )
            };
            assert!(prefix >= 4 * MIB && prefix < size);
            let mut out = other.writer(0).unwrap();
            out.push(&vec![1; MIB as usize]).unwrap();
            out.finish().unwrap();
            seed("second", other, temp.path().join("other"));
            control(&state, "second".into(), Some(false), None).unwrap();
            {
                let jobs = state.paused.lock().unwrap();
                let cache = &jobs["first"].cache;
                assert_eq!(
                    cache
                        .sibling(&folder, "pilot", &base, [7; 32], size)
                        .prefix(size, &cancel)
                        .unwrap(),
                    0
                );
                assert_eq!(cache.prefix(size, &cancel).unwrap(), prefix);
            }
            fs::write(Path::new(&dir).join("queue-prefix"), prefix.to_string()).unwrap();
            assert_eq!(run("first", "pilot", false), Ok("full"));
            assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
            assert!(state.paused.lock().unwrap().is_empty());
            return;
        }
        if mode.starts_with("lan-") {
            let speeds = Mutex::new(Speeds::default());
            let mut local = lan::Sources::load(Path::new(&dir), "pilot", &speeds).unwrap();
            let started = Instant::now();
            local.meter = Some(&meter);
            if mode == "lan-rate" {
                task.previous = None;
                task.rate = MIB;
            } else if mode == "lan-fast" {
                local.simulate_rate(1024 * MIB);
            } else if matches!(mode.as_str(), "lan-origin" | "lan-outage") {
                task.rate = 500 * MIB;
            }
            task.local = Some(&local);
            let mut last = 0;
            let receipt = task
                .run(|done| {
                    assert!(done >= last);
                    last = done;
                })
                .unwrap();
            assert_eq!(last, size);
            if mode == "lan-rate" {
                assert!(started.elapsed() >= Duration::from_secs(4));
            }
            let via_lan = matches!(mode.as_str(), "lan-fast" | "lan-outage" | "lan-rate");
            assert_eq!(receipt.patch, mode == "lan-patch");
            let report = serde_json::to_value(meter.snapshot()).unwrap();
            if receipt.patch {
                let charged = report["charged"].as_u64().unwrap();
                assert!(charged > 0 && charged < size);
            } else {
                assert!(report["charged"].is_null());
            }
            assert_eq!(receipt.origin_bytes == 0, via_lan);
            assert_eq!(fs::read(&dest).unwrap(), fs::read(&new).unwrap());
            assert_eq!(!speeds.lock().unwrap().0.is_empty(), via_lan);
            return;
        }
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
