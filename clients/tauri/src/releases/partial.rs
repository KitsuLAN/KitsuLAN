// SPDX-License-Identifier: AGPL-3.0-or-later
//! Only contiguous, verified output from execute_routed. The destination and
//! the user's previous file never enter the cache or cross the IPC boundary.
use super::{Cancellation, Error, MIB};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Seek, Write},
    path::{Path, PathBuf},
};

pub(super) struct Partial {
    path: PathBuf,
    tags: PathBuf,
    _lease: File,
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
        let mut id = blake3::Hasher::new();
        for field in [slot.as_bytes(), base.as_bytes(), &root, &size.to_le_bytes()] {
            id.update(&(field.len() as u64).to_le_bytes());
            id.update(field);
        }
        let name = dir.join(id.finalize().to_hex().as_str());
        Ok(Self {
            path: name.with_extension("part"),
            tags: name.with_extension("tags"),
            _lease: lease,
        })
    }

    pub fn clear(&self) -> Result<(), Error> {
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
            self.clear()?;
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
