//! Copies of zip members that were opened in another program. Each is recorded
//! on disk, so a save made while Loaf is closed still reaches the zip.

use crate::archive::{self, ArchiveError};
use crate::inplace;
use crate::message::{Message, MessageKey};
use crate::zipfile::{self, failed};
use crate::{fsops, zipedit};
use serde::{Deserialize, Serialize};
use std::fs;
use std::hash::{Hash, Hasher};
use std::os::unix::fs::{DirBuilderExt, MetadataExt};
use std::path::{Path, PathBuf};
use std::time::Duration;

pub type Stamp = (i64, i64, u64);

/// How long an unchanged copy stays around for a program that still has it.
const KEPT: Duration = Duration::from_secs(7 * 24 * 60 * 60);

#[derive(Serialize, Deserialize)]
pub struct Opened {
    pub archive: PathBuf,
    pub member: String,
    pub local: PathBuf,
    /// The copy as it was when it last matched the zip.
    pub stamp: Stamp,
    /// The member at that time, to notice changes made to the zip itself.
    size: u64,
    crc: u32,
}

/// What became of a saved copy.
#[derive(Debug, PartialEq)]
pub enum Synced {
    Unchanged,
    Written,
    /// The zip changed too, so the edit went into a file beside it.
    Aside(PathBuf),
}

pub fn dir() -> PathBuf {
    inplace::jobs_dir().with_file_name("opened")
}

pub fn stamp(path: &Path) -> Option<Stamp> {
    let m = fs::metadata(path).ok()?;
    Some((m.mtime(), m.mtime_nsec(), m.len()))
}

/// Size and checksum of a member, if it is still there.
fn in_zip(archive: &Path, member: &str) -> Result<Option<(u64, u32)>, ArchiveError> {
    Ok(zipedit::fingerprint(archive, &[member.to_string()])?
        .into_iter()
        .find(|e| e.0 == member)
        .map(|e| (e.1, e.2)))
}

impl Opened {
    pub fn load(record: &Path) -> Option<Opened> {
        serde_json::from_slice(&fs::read(record).ok()?).ok()
    }

    fn save(&self, record: &Path) -> Result<(), ArchiveError> {
        let data = serde_json::to_vec(self).map_err(failed)?;
        inplace::write_atomic(record, &data).map_err(failed)
    }

    /// Whether the copy holds a save the zip has not had.
    fn unsaved(&self) -> bool {
        stamp(&self.local).is_some_and(|now| now != self.stamp)
    }
}

/// Extracts `member` for another program and records it. Returns the record.
/// An encrypted member goes under `runtime`, which is gone after logout, so
/// its contents never stay on disk.
pub fn open(
    dir: &Path,
    runtime: &Path,
    archive: &Path,
    member: &str,
    password: &str,
) -> Result<PathBuf, ArchiveError> {
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    (archive, member).hash(&mut hasher);
    let key = format!("{:016x}", hasher.finish());
    let record = dir.join(format!("{key}.json"));
    // Extracting again would throw away a save not yet in the zip.
    if Opened::load(&record).is_some_and(|o| o.unsaved()) {
        return Ok(record);
    }
    let encrypted = zipfile::infos(&mut zipfile::open(archive)?)?
        .iter()
        .any(|i| i.member == member && i.encrypted);
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)
        .map_err(failed)?;
    let target = if encrypted { runtime } else { dir }.join(&key);
    let local = archive::extract_member(archive, member, &target, password)?;
    let (size, crc) = in_zip(archive, member)?.ok_or_else(|| failed("member is gone"))?;
    Opened {
        archive: archive.to_path_buf(),
        member: member.to_string(),
        stamp: stamp(&local).ok_or_else(|| failed("nothing was extracted"))?,
        local,
        size,
        crc,
    }
    .save(&record)?;
    Ok(record)
}

/// Puts a changed copy back into its zip.
pub fn sync(record: &Path, password: &str) -> Result<Synced, ArchiveError> {
    let Some(mut opened) = Opened::load(record) else {
        return Ok(Synced::Unchanged);
    };
    let Some(now) = stamp(&opened.local).filter(|now| *now != opened.stamp) else {
        return Ok(Synced::Unchanged);
    };
    if in_zip(&opened.archive, &opened.member)? != Some((opened.size, opened.crc)) {
        let name = opened.local.file_name().and_then(|n| n.to_str());
        let beside = opened.archive.parent().unwrap_or(Path::new("/"));
        let aside = fsops::unique_name(beside, name.unwrap_or("edited"));
        fs::copy(&opened.local, &aside).map_err(failed)?;
        opened.stamp = now;
        opened.save(record)?;
        return Ok(Synced::Aside(aside));
    }
    zipedit::replace(&opened.archive, &opened.member, &opened.local, password)?;
    (opened.size, opened.crc) = in_zip(&opened.archive, &opened.member)?
        .ok_or_else(|| failed(Message::key(MessageKey::ArchiveErrorChanged)))?;
    opened.stamp = now;
    opened.save(record)?;
    Ok(Synced::Written)
}

/// The records worth watching. Old ones with nothing left to save are removed.
pub fn pending(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
        let record = entry.path();
        if record.extension().is_none_or(|e| e != "json") {
            continue;
        }
        let Some(opened) = Opened::load(&record) else {
            continue;
        };
        let old = entry
            .metadata()
            .and_then(|m| m.modified())
            .is_ok_and(|at| at.elapsed().is_ok_and(|age| age > KEPT));
        if stamp(&opened.local).is_none() || (old && !opened.unsaved()) {
            let _ = fs::remove_file(&opened.local);
            let _ = fs::remove_file(record.with_extension("lock"));
            let _ = fs::remove_file(&record);
            let _ = fs::remove_dir(record.with_extension(""));
        } else {
            found.push(record);
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(archive: &Path, member: &str, into: &Path) -> Vec<u8> {
        let _ = fs::remove_dir_all(into);
        fs::read(archive::extract_member(archive, member, into, "").unwrap()).unwrap()
    }

    #[test]
    fn a_save_made_while_nothing_watched_still_reaches_the_zip() {
        let d = std::env::temp_dir().join(format!("loaf-opened-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("src")).unwrap();
        fs::write(d.join("src/a.txt"), b"one").unwrap();
        let arch = d.join("a.zip");
        zipfile::compress(&arch, &d.join("src"), &[d.join("src/a.txt")], "", &|| false).unwrap();
        let (records, runtime, out) = (d.join("opened"), d.join("run"), d.join("out"));

        let record = open(&records, &runtime, &arch, "a.txt", "").unwrap();
        let local = Opened::load(&record).unwrap().local;
        assert_eq!(sync(&record, ""), Ok(Synced::Unchanged));
        fs::write(&local, b"two, saved later").unwrap();
        // Opening again keeps the save.
        assert_eq!(
            open(&records, &runtime, &arch, "a.txt", "").unwrap(),
            record
        );
        assert_eq!(pending(&records), std::slice::from_ref(&record));
        assert_eq!(sync(&record, ""), Ok(Synced::Written));
        assert_eq!(read(&arch, "a.txt", &out), b"two, saved later");

        // The zip changes under the copy: neither version is lost.
        fs::write(d.join("other"), b"changed in the zip").unwrap();
        zipedit::replace(&arch, "a.txt", &d.join("other"), "").unwrap();
        fs::write(&local, b"three, from the editor").unwrap();
        let Ok(Synced::Aside(aside)) = sync(&record, "") else {
            panic!("expected a copy beside the zip");
        };
        assert_eq!(fs::read(aside).unwrap(), b"three, from the editor");
        assert_eq!(read(&arch, "a.txt", &out), b"changed in the zip");
        fs::remove_dir_all(&d).unwrap();
    }
}
