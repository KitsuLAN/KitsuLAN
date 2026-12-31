// SPDX-License-Identifier: AGPL-3.0-or-later
//! Verified output prefixes and separate SDK checkpoints for intermediate
//! versions. Local source and destination paths never cross the IPC boundary.
use super::{Cancellation, Error, Journal, MIB};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Seek, Write},
    path::{Path, PathBuf},
};

pub(super) struct Partial {
    path: PathBuf,
    tags: PathBuf,
    lease: std::sync::Arc<File>,
}

impl Partial {
    pub fn open(
        dir: &Path,
        slot: &str,
        base: &str,
        root: [u8; 32],
        size: u64,
    ) -> Result<Self, Error> {
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.recursive(true).create(dir)?;
        let lease = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(dir.join("lock"))?;
        lease.try_lock().map_err(std::io::Error::from)?;
        Ok(Self::with_lease(lease.into(), dir, slot, base, root, size))
    }

    // One writer per instance. Paused jobs keep the same process-wide
    // lease, but each must own a distinct checkpoint.
    pub fn sibling(&self, dir: &Path, slot: &str, base: &str, root: [u8; 32], size: u64) -> Self {
        Self::with_lease(self.lease.clone(), dir, slot, base, root, size)
    }

    pub fn same_file(&self, other: &Self) -> bool {
        self.path == other.path
    }

    fn with_lease(
        lease: std::sync::Arc<File>,
        dir: &Path,
        slot: &str,
        base: &str,
        root: [u8; 32],
        size: u64,
    ) -> Self {
        let mut id = blake3::Hasher::new();
        for field in [slot.as_bytes(), base.as_bytes(), &root, &size.to_le_bytes()] {
            id.update(&(field.len() as u64).to_le_bytes());
            id.update(field);
        }
        let name = dir.join(id.finalize().to_hex().as_str());
        Self {
            path: name.with_extension("part"),
            tags: name.with_extension("tags"),
            lease,
        }
    }

    // Keep the secret outside the SDK journal. The cache lease protects both
    // files and the journal for the lifetime of the transfer.
    fn chain_dir(&self) -> PathBuf {
        self.path.with_extension("chain")
    }
    fn chain_key(&self) -> PathBuf {
        self.path.with_extension("key")
    }

    fn clear_chain(&self) -> Result<(), Error> {
        for result in [
            fs::remove_dir_all(self.chain_dir()),
            fs::remove_file(self.chain_key()),
        ] {
            match result {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
                _ => {}
            }
        }
        Ok(())
    }

    pub fn has_chain(&self) -> Result<bool, Error> {
        let dir = self.chain_dir();
        if !dir.try_exists()? || !self.chain_key().try_exists()? {
            return Ok(false);
        }
        if !dir.symlink_metadata()?.is_dir() || !self.chain_key().symlink_metadata()?.is_file() {
            return Err(Error::Invalid);
        }
        for item in fs::read_dir(dir)? {
            let item = item?;
            if item.file_type()?.is_file()
                && item.path().extension().is_some_and(|ext| ext == "part")
            {
                return Ok(true);
            }
        }
        Ok(false)
    }

    pub fn journal(
        &self,
        installation: u64,
        original: ([u8; 32], u64),
        versions: &[([u8; 32], u64)],
    ) -> Result<Journal, Error> {
        let mut identity = blake3::Hasher::new();
        for (root, size) in std::iter::once(&original).chain(versions) {
            identity.update(root);
            identity.update(&size.to_le_bytes());
        }
        let binding = identity.finalize();
        let mut record = [0; 64];
        let path = self.chain_key();
        if self.has_chain()? && path.metadata()?.len() == 64 {
            File::open(&path)?.read_exact(&mut record)?;
            if &record[..32] == binding.as_bytes() && record[32..] != [0; 32] {
                return Journal::open_compact(
                    &self.chain_dir(),
                    installation,
                    record[32..].try_into().unwrap(),
                );
            }
        }
        self.clear_chain()?;
        let mut key = [0; 32];
        getrandom::fill(&mut key).map_err(|_| Error::Invalid)?;
        let mut tmp = tempfile::NamedTempFile::new_in(path.parent().ok_or(Error::Invalid)?)?;
        tmp.write_all(binding.as_bytes())?;
        tmp.write_all(&key)?;
        tmp.as_file().sync_all()?;
        tmp.persist_noclobber(path)
            .map_err(|e| Error::Io(e.error))?;
        Journal::open_compact(&self.chain_dir(), installation, key)
    }

    // Only the four paths derived from a public object's cache key. Reject
    // unexpected entries instead of following links or traversing arbitrary trees.
    pub fn bytes(&self) -> Result<u64, Error> {
        let mut bytes = 0u64;
        for path in [&self.path, &self.tags, &self.chain_key(), &self.chain_dir()] {
            let meta = match path.symlink_metadata() {
                Ok(meta) => meta,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.into()),
            };
            if path == &self.chain_dir() && meta.is_dir() {
                for entry in fs::read_dir(path)? {
                    let meta = entry?.path().symlink_metadata()?;
                    if !meta.is_file() {
                        return Err(Error::Invalid);
                    }
                    bytes = bytes.checked_add(meta.len()).ok_or(Error::Invalid)?;
                }
            } else if meta.is_file() && path != &self.chain_dir() {
                bytes = bytes.checked_add(meta.len()).ok_or(Error::Invalid)?;
            } else {
                return Err(Error::Invalid);
            }
        }
        Ok(bytes)
    }

    // Scan only our canonical checkpoint names. The caller holds the writer
    // lease for the whole scan and deletion pass. Never traverse a symlink.
    pub fn maintain(
        &self,
        dir: &Path,
        protected: &[&Partial],
        limit: u64,
        trim: bool,
    ) -> Result<u64, Error> {
        use std::{collections::BTreeMap, time::SystemTime};
        let mut names = BTreeMap::new();
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            let path = entry.path();
            let Some(name) = path.file_stem().and_then(|v| v.to_str()) else {
                continue;
            };
            if name.len() != 64
                || !name
                    .bytes()
                    .all(|c| c.is_ascii_digit() || matches!(c, b'a'..=b'f'))
                || !matches!(
                    path.extension().and_then(|v| v.to_str()),
                    Some("part" | "tags" | "chain" | "key")
                )
            {
                continue;
            }
            let touched = names
                .entry(dir.join(name))
                .or_insert(SystemTime::UNIX_EPOCH);
            *touched = (*touched).max(path.symlink_metadata()?.modified()?);
        }
        let mut total = 0u64;
        let mut candidates = Vec::new();
        for (name, touched) in names {
            let cache = Self {
                lease: self.lease.clone(),
                path: name.with_extension("part"),
                tags: name.with_extension("tags"),
            };
            let size = cache.bytes()?;
            total = total.checked_add(size).ok_or(Error::Invalid)?;
            if trim && limit > 0 && !protected.iter().any(|other| other.same_file(&cache)) {
                candidates.push((touched, size, cache));
            }
        }
        candidates.sort_by_key(|c| c.0);
        for (_, size, cache) in candidates {
            if total <= limit {
                break;
            }
            cache.clear()?;
            total -= size;
        }
        Ok(total)
    }

    pub fn clear(&self) -> Result<(), Error> {
        self.clear_chain()?;
        self.clear_prefix()
    }

    fn clear_prefix(&self) -> Result<(), Error> {
        for p in [&self.tags, &self.path] {
            match fs::remove_file(p) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
                _ => {}
            }
        }
        Ok(())
    }

    // A crash can leave a short write or a tag ahead of the actual data.
    // Return only whole MiB blocks, aligned to the SDK's verified groups.
    pub fn prefix(&self, size: u64, cancel: &Cancellation) -> Result<u64, Error> {
        if !self.tags.try_exists()? || !self.path.try_exists()? {
            return Ok(0);
        }
        for p in [&self.path, &self.tags] {
            if !fs::symlink_metadata(p)?.is_file() {
                return Err(Error::Invalid);
            }
        }
        let mut file = File::open(&self.path)?;
        let mut tags = File::open(&self.tags)?;
        let mut buf = vec![0; MIB as usize];
        let mut at = 0;
        while at + MIB < size {
            if cancel.cancelled() {
                return Err(Error::Cancelled);
            }
            let mut tag = [0; 32];
            if tags.read_exact(&mut tag).is_err()
                || file.read_exact(&mut buf).is_err()
                || blake3::hash(&buf).as_bytes() != &tag
            {
                break;
            }
            at += MIB;
        }
        Ok(at)
    }

    pub fn writer(&self, offset: u64) -> Result<Writer, Error> {
        if offset == 0 {
            self.clear_prefix()?;
        }
        let append = |path: &Path, len: u64| -> std::io::Result<File> {
            let mut f = OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .open(path)?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                if f.metadata()?.nlink() != 1 {
                    return Err(std::io::ErrorKind::InvalidInput.into());
                }
            }
            f.set_len(len)?;
            f.seek(std::io::SeekFrom::Start(len))?;
            Ok(f)
        };
        Ok(Writer {
            data: append(&self.path, offset)?,
            tags: append(&self.tags, offset / MIB * 32)?,
            hash: blake3::Hasher::new(),
        })
    }

    pub fn publish(
        &self,
        dest: &Path,
        cancel: &Cancellation,
        root: [u8; 32],
        size: u64,
    ) -> Result<(), Error> {
        if super::digest(&self.path, cancel)? != (root, size) {
            self.clear()?;
            return Err(Error::Integrity);
        }
        if cancel.cancelled() {
            return Err(Error::Cancelled);
        }
        let staged = tempfile::TempPath::try_from_path(&self.path)?;
        if let Err(e) = staged.persist_noclobber(dest) {
            e.path.keep().map_err(|e| Error::Io(e.error))?;
            if e.error.kind() != std::io::ErrorKind::CrossesDevices {
                return Err(e.error.into());
            }
            // Cross-volume copy stays invisible until its own full verification.
            let mut tmp = tempfile::NamedTempFile::new_in(dest.parent().ok_or(Error::Invalid)?)?;
            let mut input = File::open(&self.path)?;
            let mut buf = vec![0; MIB as usize];
            loop {
                if cancel.cancelled() {
                    return Err(Error::Cancelled);
                }
                let n = input.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                tmp.write_all(&buf[..n])?;
            }
            tmp.as_file().sync_all()?;
            if super::digest(tmp.path(), cancel)? != (root, size) {
                return Err(Error::Integrity);
            }
            tmp.persist_noclobber(dest)
                .map_err(|e| Error::Io(e.error))?;
        }
        self.clear()
    }
}

pub(super) struct Writer {
    data: File,
    tags: File,
    hash: blake3::Hasher,
}

impl Writer {
    pub fn push(&mut self, mut bytes: &[u8]) -> Result<(), Error> {
        while !bytes.is_empty() {
            let n = bytes.len().min((MIB - self.hash.count()) as usize);
            self.data.write_all(&bytes[..n])?;
            self.hash.update(&bytes[..n]);
            if self.hash.count() == MIB {
                self.tags.write_all(self.hash.finalize().as_bytes())?;
                self.hash.reset();
            }
            bytes = &bytes[n..];
        }
        Ok(())
    }
    pub fn finish(self) -> Result<(), Error> {
        self.data.sync_all()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maintenance_counts_the_whole_object_and_prefers_older_data() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        let old = Partial::open(d, "a", "host", [1; 32], 99).unwrap();
        let new = old.sibling(d, "b", "host", [2; 32], 99);
        fs::write(&old.path, [0; 16]).unwrap();
        fs::write(&old.tags, [0; 32]).unwrap();
        for path in [&old.path, &old.tags] {
            File::options()
                .write(true)
                .open(path)
                .unwrap()
                .set_modified(
                    std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(999999999),
                )
                .unwrap();
        }
        fs::create_dir(new.chain_dir()).unwrap();
        fs::write(new.chain_dir().join("x.part"), [0; 48]).unwrap();
        fs::write(new.chain_key(), [0; 64]).unwrap();
        assert_eq!(old.maintain(d, &[], 112, true).unwrap(), 112);
        assert_eq!(old.bytes().unwrap(), 0);
        assert_eq!(new.bytes().unwrap(), 112);
    }

    #[test]
    fn maintenance_only_evicts_inactive_objects_when_enabled() {
        let dir = tempfile::tempdir().unwrap();
        let d = dir.path();
        let a = Partial::open(d, "a", "host", [1; 32], 99).unwrap();
        let b = a.sibling(d, "b", "host", [2; 32], 99);
        fs::write(&a.path, [0; 64]).unwrap();
        fs::write(&b.path, [0; 64]).unwrap();
        fs::write(d.join("other.part"), [0; 32]).unwrap();
        assert_eq!(a.maintain(d, &[], 0, true).unwrap(), 128);
        assert_eq!(a.maintain(d, &[], 10, false).unwrap(), 128);
        assert_eq!(a.maintain(d, &[&a], 10, true).unwrap(), 64);
        assert!(a.path.exists() && !b.path.exists() && d.join("other.part").exists());
    }

    #[test]
    fn chain_key_follows_the_original_and_ordered_history() {
        let dir = tempfile::tempdir().unwrap();
        let cache = Partial::open(dir.path(), "a", "host", [4; 32], 16).unwrap();
        let versions = [([2; 32], 8), ([3; 32], 12)];
        let original = ([1; 32], 4);
        let open = |base, history: &[([u8; 32], u64)]| {
            cache.journal(1, base, history).unwrap();
            fs::read(cache.chain_key()).unwrap()
        };
        let first = open(original, &versions);
        let marker = cache.chain_dir().join("test.part");
        fs::write(&marker, b"checkpoint").unwrap();
        cache.writer(0).unwrap();
        assert_eq!(open(original, &versions), first);
        assert!(marker.exists());
        let next = open(original, &versions[1..]);
        assert!(!marker.exists());
        assert_ne!(&first[32..], &next[32..]);
        fs::write(&marker, b"checkpoint").unwrap();
        open(([5; 32], 4), &versions[1..]);
        assert!(!marker.exists());
        cache.clear().unwrap();
        assert!(!cache.chain_dir().exists());
        assert!(!cache.chain_key().exists());
    }

    #[test]
    fn restart_rechecks_blocks_and_isolates_slots_and_origins() {
        let dir = tempfile::tempdir().unwrap();
        let size = 3 * MIB + 5;
        let open = |slot, base| Partial::open(dir.path(), slot, base, [1; 32], size).unwrap();
        let cancel = Cancellation::default();
        {
            let cache = open("a", "host");
            assert!(Partial::open(dir.path(), "a", "host", [1; 32], size).is_err());
            let mut out = cache.writer(0).unwrap();
            out.push(&[1; 17]).unwrap();
            out.push(&vec![2; 2 * MIB as usize]).unwrap();
            out.finish().unwrap();
        }
        assert_eq!(open("b", "host").prefix(size, &cancel).unwrap(), 0);
        assert_eq!(open("a", "other").prefix(size, &cancel).unwrap(), 0);
        let cache = open("a", "host");
        assert_eq!(cache.prefix(size, &cancel).unwrap(), 2 * MIB);
        let mut file = File::options().write(true).open(&cache.path).unwrap();
        file.seek(std::io::SeekFrom::Start(MIB + 1)).unwrap();
        file.write_all(&[0]).unwrap();
        drop(file);
        assert_eq!(cache.prefix(size, &cancel).unwrap(), MIB);
        cache.clear().unwrap();
        assert_eq!(cache.prefix(size, &cancel).unwrap(), 0);
    }

    #[test]
    fn publication_checks_identity_and_never_replaces() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("save");
        fs::write(&dest, b"mine").unwrap();
        let cancel = Cancellation::default();
        let root = *blake3::hash(b"new").as_bytes();
        let cache = Partial::open(dir.path(), "a", "host", root, 3).unwrap();
        cache.writer(0).unwrap().push(b"new").unwrap();
        assert!(cache.publish(&dest, &cancel, root, 3).is_err());
        assert_eq!(fs::read(&dest).unwrap(), b"mine");
        assert!(cache.path.exists());
        assert!(matches!(
            cache.publish(&dest, &cancel, [0; 32], 3),
            Err(Error::Integrity)
        ));
        assert!(!cache.path.exists());
    }
}
