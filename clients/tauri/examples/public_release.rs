// SPDX-License-Identifier: AGPL-3.0-or-later
//! Native pilot. Only the operator supplies URLs and local paths, never a WebView.
use kitsunebi_http::{
    Access, AdaptiveReport, AdaptiveSources, Client, Error, PeerOptions, scan::Extent,
};
use std::{io::Write, path::Path};
use tempfile::{NamedTempFile, tempdir};

const BLOCK: u64 = 1 << 20;

#[derive(Default, Debug)]
struct Report {
    local: u64,
    http: u64,
    http_body: u64,
}

struct Release<'a> {
    base: &'a str,
    mirrors: &'a [&'a str],
    root: blake3::Hash,
    size: u64,
}

impl Release<'_> {
    fn download(
        &self,
        mut candidate: Option<&Path>,
        destination: &Path,
        mut progress: impl FnMut(u64, u64) -> bool,
    ) -> Result<Report, Error> {
        if destination.try_exists()? || self.size > 1 << 40 {
            return Err(Error::Invalid);
        }
        if let Some(path) = candidate
            && !path.symlink_metadata()?.is_file()
        {
            return Err(Error::Invalid);
        }
        let cache = tempdir()?;
        let client = Client::new(self.base)?
            .with_cache(cache.path())
            .with_mirrors(self.mirrors)?
            .with_recovery(3, 30_000)?;
        let session = client
            .blob(*self.root.as_bytes(), self.size, Access::Public)?
            .session(8 * BLOCK)?;
        let mut output = NamedTempFile::new_in(destination.parent().ok_or(Error::Invalid)?)?;
        let mut hash = blake3::Hasher::new();
        let mut report = Report::default();
        let mut start = 0;
        while start < self.size {
            if !progress(start, self.size) {
                return Err(Error::Cancelled);
            }
            let end = (start + BLOCK).min(self.size);
            if let Some(path) = candidate {
                // SDK exposes adaptive scheduling under bittorrent. No peers, tracker or TCP budget.
                let sources = AdaptiveSources {
                    local: Some(path),
                    peers: None,
                    http_budget: (end - start) * 3,
                    options: PeerOptions {
                        info_hash: [0; 20],
                        peer_id: [0; 20],
                        piece_length: 0,
                        timeout_ms: 0,
                        tree_bytes: 16 * BLOCK,
                        payload_budget: 0,
                    },
                };
                let mut r = AdaptiveReport::default();
                session.prefetch_adaptive_parallel(
                    sources,
                    &[Extent {
                        offset: start,
                        len: end - start,
                        status: 0,
                    }],
                    2,
                    &mut r,
                    |done, _| progress(start + done, self.size),
                )?;
                report.local += r.local.verified_bytes;
                report.http_body += r.http_body_bytes;
                // Stop issuing per-group requests when the candidate is unusable.
                if r.local.verified_bytes == 0 && (r.local.failures > 0 || r.proof_fallbacks > 0) {
                    candidate = None;
                }
            }
            // With no candidate the SDK can fetch a whole block per request.
            let bytes = session.read(start..end, None)?;
            output.write_all(&bytes)?;
            hash.update(&bytes);
            start = end;
        }
        if hash.finalize() != self.root {
            return Err(Error::Integrity);
        }
        if !progress(self.size, self.size) {
            return Err(Error::Cancelled);
        }
        output
            .persist_noclobber(destination)
            .map_err(|e| Error::Io(e.error))?;
        report.http = self.size - report.local;
        report.http_body += session.stats().response_bytes;
        Ok(report)
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [base, hash, size, dest, local, rest @ ..] = args.as_slice() else {
        return Err("BASE BLAKE3 SIZE NEW_FILE OLD_FILE_OR_DASH [MIRROR ...]".into());
    };
    let mirrors: Vec<_> = rest.iter().map(String::as_str).collect();
    let release = Release {
        base,
        mirrors: &mirrors,
        root: hash.parse()?,
        size: size.parse()?,
    };
    let now = std::time::Instant::now();
    let result = release.download(
        (local != "-").then(|| Path::new(local)),
        Path::new(dest),
        |_, _| true,
    )?;
    println!(
        "{}",
        serde_json::json!({
            "local_bytes": result.local, "http_bytes": result.http,
            "response_bytes": result.http_body, "elapsed_ms": now.elapsed().as_millis()
        })
    );
    Ok(())
}
