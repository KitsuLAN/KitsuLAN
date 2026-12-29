// SPDX-License-Identifier: AGPL-3.0-or-later
//! One process, one cold public session. No production state or credentials.
use kitsunebi_http::{
    Access, Client, Error, InstallOptions,
    queue::InstallQueue,
    selection::delivery::{cost::Policy, *},
};
use serde_json::json;
use std::{
    env,
    fs::{self, File},
    io::{Seek, SeekFrom, Write},
    time::Instant,
};

const M: u64 = 1 << 20;
const OLD: u64 = 16 * M;
const SIZE: u64 = OLD + 65536;
const MEMORY: u64 = 64 * M;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [base, old, new, mode, mbps, count] = args.as_slice() else {
        panic!("BASE OLD_ROOT NEW_ROOT MODE MBPS COUNT")
    };
    let n: usize = count.parse()?;
    let mode = mode.as_str();
    let old = *blake3::Hash::from_hex(old)?.as_bytes();
    let root = *blake3::Hash::from_hex(new)?.as_bytes();
    let rate = match mbps.as_str() {
        "0" if mode == "calibrated" => 160 * M,
        "0" => 500 * M,
        "100" => 12_500_000,
        _ => panic!(),
    };
    let dir = tempfile::tempdir_in(".")?;
    let original = dir.path().join("previous");
    fs::hard_link("old", &original)?;
    let target = Target {
        root,
        size: SIZE,
        scope: [0; 32],
        representation: 0,
    };
    let revision = Revision {
        snapshot: root,
        installation: 1,
        generation: 0,
    };
    let mut files = (0..n)
        .map(|id| tempfile::NamedTempFile::new_in(dir.path()).map(|f| (f, id)))
        .collect::<Result<Vec<_>, _>>()?;
    let start = Instant::now();
    let client = Client::new(base)?;
    let session = client.blob(root, SIZE, Access::Public)?.session(0)?;
    let queue = InstallQueue::new(1, MEMORY, 0)?;
    let exec = Executor::new(&queue, revision, [(target, &session)])?;
    let requests: Vec<_> = (0..n)
        .map(|id| Request {
            target,
            consumer: id as u64,
            offset: 0,
            len: SIZE,
            rank: 0,
            required: true,
        })
        .collect();
    let plan = plan(
        revision,
        &requests,
        Coverage {
            revision,
            ranges: &[],
        },
    )?;
    // Enumerate a delta candidate without pre-pricing decoding twice. The outer
    // policy compares it to verified using the actual profile below.
    let install = if mode == "full" {
        None
    } else {
        let options = InstallOptions {
            network_budget: MEMORY,
            disk_budget: MEMORY,
            memory_budget: MEMORY,
            tree_bytes: 0,
            bytes_per_second: rate,
            latency_us: 500,
            decode_bytes_per_second: 0,
        };
        let candidate = session.plan_install(
            options,
            None,
            Some(((old, OLD), &original)),
            None,
            |_, _| true,
        )?;
        assert_eq!(
            candidate.estimate().strategy,
            2,
            "fixture needs a KND1 plan"
        );
        Some(candidate)
    };
    let mut inputs = Vec::new();
    let mut metadata = 0;
    if let Some(i) = install.as_ref() {
        metadata = i.estimate().metadata_bytes;
        inputs.push(RouteInput::Install {
            plan: i,
            scratch: dir.path(),
            disk_read: OLD,
            seeks: 1,
        });
    }
    let budget = match mode {
        "knd1" => M,
        "budget" => 4096,
        _ => MEMORY,
    };
    let policy = Policy {
        network_bps: rate,
        disk_bps: 500 * M,
        decode_bps: 400 * M,
        verify_bps: 1000 * M,
        latency_us: 500,
        seek_us: 100,
        network_budget: budget,
        buffer_budget: MEMORY,
        temporary_budget: MEMORY,
        paid_metadata: metadata,
        knr1: false,
        bridge_budget: 0,
    };
    let route = Routing {
        target,
        policy,
        inputs: &inputs,
        max_replans: 1,
    };
    if mode == "gone" {
        fs::remove_file(&original)?;
    }
    let planned = start.elapsed();
    let mut report = RoutedReport::default();
    let result = exec.execute_routed(
        &plan,
        route,
        &Default::default(),
        &mut report,
        |_, slice, bytes| {
            if mode == "writer" && slice.consumer == 0 && slice.offset >= M {
                return Err(Error::Io(std::io::Error::other("simulated write failure")));
            }
            let file = &mut files[slice.consumer as usize].0;
            file.seek(SeekFrom::Start(slice.offset))?;
            file.write_all(bytes)?;
            Ok(())
        },
    );
    let delivered = start.elapsed();
    match mode {
        "budget" => {
            assert!(matches!(result, Err(Error::Limit)), "{result:?}");
            assert!(report.needed.unwrap() > budget);
        }
        "corrupt" => assert!(matches!(result, Err(Error::Integrity)), "{result:?}"),
        _ => result?,
    }
    let mut published = Vec::new();
    for (f, id) in files {
        let status = &report.delivery.consumers[&(id as u64)];
        if matches!(mode, "budget" | "corrupt") {
            assert_eq!(status.delivered, 0);
            continue;
        }
        if mode == "writer" && id == 0 {
            assert!(matches!(status.error.as_deref(), Some(Error::Io(_))));
            assert_eq!(status.delivered, M);
            continue;
        }
        assert!(status.error.is_none());
        assert_eq!(status.delivered, SIZE);
        assert_eq!(f.as_file().metadata()?.len(), SIZE);
        let mut h = blake3::Hasher::new();
        std::io::copy(&mut File::open(f.path())?, &mut h)?;
        assert_eq!(*h.finalize().as_bytes(), root);
        let path = dir.path().join(format!("dest-{id}"));
        f.persist_noclobber(&path)?;
        published.push(id);
    }
    let total = start.elapsed();
    assert!(report.charged <= budget);
    let choices: Vec<_> = report
        .choices
        .iter()
        .map(|q| match q.source {
            Some(s) => format!("{s:?}"),
            None => format!("{:?}", q.transport),
        })
        .collect();
    println!(
        "{}",
        json!({"mode":mode,"mbps":mbps.parse::<u32>()?,"consumers":n,"routes":choices,
        "network_bytes_per_second":rate,
        "planning_us":planned.as_micros(),"delivery_us":(delivered-planned).as_micros(),
        "total_us":total.as_micros(),"metadata":metadata,"charged":report.charged,"needed":report.needed,
        "budget":budget,"replans":report.replans,"published":published})
    );
    let mut before = blake3::Hasher::new();
    std::io::copy(&mut File::open("old")?, &mut before)?;
    assert_eq!(*before.finalize().as_bytes(), old);
    Ok(())
}
