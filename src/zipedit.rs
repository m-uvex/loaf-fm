//! Changes inside a zip: add, delete and rename. Each change writes a new
//! archive next to the old one and renames it into place, so a crash or a
//! cancel leaves the original as it was. Kept entries are copied as they are,
//! without being decompressed or needing a password.

use crate::archive::{self, clean_member, ArchiveError};
use crate::message::{Message, MessageKey};
use crate::zipfile::{self, failed};
use ::zip::write::SimpleFileOptions;
use ::zip::ZipWriter;
use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Read};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::SystemTime;

/// One change at a time: two writers would drop each other's work.
static LOCK: Mutex<()> = Mutex::new(());

type Writer = ZipWriter<BufWriter<File>>;

/// Whether changes can be made to `archive`.
pub fn editable(archive: &Path) -> bool {
    archive::kind_of(archive) == Some(archive::Kind::Zip)
        && zipfile::can_read(archive)
        && OpenOptions::new().write(true).open(archive).is_ok()
}

fn exists_error(name: &str) -> ArchiveError {
    failed(Message::key(MessageKey::OutcomeRenameExists).text(name))
}

fn not_found() -> ArchiveError {
    failed(Message::key(MessageKey::ArchiveErrorNotFound))
}

fn within(member: &str, root: &str) -> bool {
    member
        .strip_prefix(root)
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

fn parent_of(member: &str) -> &str {
    member.rsplit_once('/').map_or("", |(dir, _)| dir)
}

fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() {
        name.to_string()
    } else {
        format!("{}/{}", dir, name)
    }
}

/// Every file and folder in the archive, including folders only implied by
/// the paths below them.
pub fn names(archive: &Path) -> Result<HashSet<String>, ArchiveError> {
    let entries = zipfile::list(archive)?;
    Ok(archive::with_implied_dirs(entries)
        .into_iter()
        .map(|e| e.path)
        .collect())
}

/// Writes the archive again. `map` gives each entry its new path, or `None`
/// to drop it; `append` adds new ones.
fn rewrite(
    archive: &Path,
    cancelled: &dyn Fn() -> bool,
    map: &dyn Fn(&str) -> Option<String>,
    append: impl FnOnce(&mut Writer) -> Result<(), ArchiveError>,
) -> Result<(), ArchiveError> {
    static SERIAL: AtomicU64 = AtomicU64::new(0);
    // A link to an archive must stay a link.
    let real = fs::canonicalize(archive).map_err(failed)?;
    let before = fs::metadata(&real).map_err(failed)?;
    let mut old = zipfile::open(&real)?;
    let temp = real.with_file_name(format!(
        ".loaf-part-{}-{}.zip",
        std::process::id(),
        SERIAL.fetch_add(1, Ordering::Relaxed)
    ));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)
        .map_err(failed)?;
    let result = (|| {
        file.set_permissions(before.permissions()).map_err(failed)?;
        let mut zip = ZipWriter::new(BufWriter::new(file));
        for index in 0..old.len() {
            if cancelled() {
                return Err(ArchiveError::Cancelled);
            }
            let entry = old.by_index_raw(index).map_err(failed)?;
            let member = clean_member(&entry.name().map_err(failed)?);
            match map(&member) {
                None => {}
                Some(to) if to == member => zip.raw_copy_file(entry).map_err(failed)?,
                Some(to) => {
                    let to = if entry.is_dir() {
                        format!("{}/", to)
                    } else {
                        to
                    };
                    zip.raw_copy_file_rename(entry, to).map_err(failed)?;
                }
            }
        }
        append(&mut zip)?;
        zip.set_raw_comment(old.comment().into()).map_err(failed)?;
        let file = zip.finish().map_err(failed)?;
        let file = file.into_inner().map_err(failed)?;
        file.sync_all().map_err(failed)?;
        let now = fs::metadata(&real).map_err(failed)?;
        if (now.ino(), now.len(), now.mtime(), now.mtime_nsec())
            != (
                before.ino(),
                before.len(),
                before.mtime(),
                before.mtime_nsec(),
            )
        {
            return Err(failed(Message::key(MessageKey::ArchiveErrorChanged)));
        }
        fs::rename(&temp, &real).map_err(failed)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

fn folder_entry(zip: &mut Writer, member: &str) -> Result<(), ArchiveError> {
    zip.add_directory(member, SimpleFileOptions::default())
        .map_err(failed)
}

/// Deletes `members` and everything inside them.
pub fn remove(
    archive: &Path,
    members: &[String],
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let all = names(archive)?;
    let dropped = |m: &str| members.iter().any(|root| within(m, root));
    let explicit: HashSet<String> = zipfile::list(archive)?
        .into_iter()
        .map(|e| e.path)
        .collect();
    // A folder that only existed through what it held must not vanish.
    let emptied: HashSet<&str> = members
        .iter()
        .map(|m| parent_of(m))
        .filter(|dir| !dir.is_empty() && !dropped(dir) && !explicit.contains(*dir))
        .filter(|dir| {
            !all.iter()
                .any(|m| m != dir && within(m, dir) && !dropped(m))
        })
        .collect();
    rewrite(
        archive,
        cancelled,
        &|m| (!dropped(m)).then(|| m.to_string()),
        |zip| emptied.iter().try_for_each(|dir| folder_entry(zip, dir)),
    )
}

/// Name, size, checksum and time of every entry at or below `members`.
pub type Fingerprint = Vec<(String, u64, u32, Option<SystemTime>)>;

pub fn fingerprint(archive: &Path, members: &[String]) -> Result<Fingerprint, ArchiveError> {
    let mut zip = zipfile::open(archive)?;
    let mut all: Fingerprint = zipfile::infos(&mut zip)?
        .into_iter()
        .filter(|i| members.iter().any(|root| within(&i.member, root)))
        .map(|i| (i.member, i.size, i.crc, i.modified))
        .collect();
    all.sort();
    Ok(all)
}

/// `remove`, refused when what is there is no longer what was added.
pub fn remove_unchanged(
    archive: &Path,
    members: &[String],
    made: &Fingerprint,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    if fingerprint(archive, members)? != *made {
        return Err(failed(Message::key(MessageKey::ArchiveErrorChanged)));
    }
    remove(archive, members, cancelled)
}

/// Renames a file or folder where it is.
pub fn rename(
    archive: &Path,
    member: &str,
    name: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<String, ArchiveError> {
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let all = names(archive)?;
    let to = join(parent_of(member), name);
    if !all.contains(member) {
        return Err(not_found());
    }
    if all.contains(&to) {
        return Err(exists_error(name));
    }
    rewrite(
        archive,
        cancelled,
        &|m| {
            Some(if within(m, member) {
                format!("{}{}", to, &m[member.len()..])
            } else {
                m.to_string()
            })
        },
        |_| Ok(()),
    )?;
    Ok(to)
}

/// "a.txt" becomes "a (2).txt" while the name is taken.
fn free_name(dir: &str, name: &str, is_dir: bool, taken: &HashSet<String>) -> String {
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 && !is_dir => name.split_at(i),
        _ => (name, ""),
    };
    let mut member = join(dir, name);
    let mut n = 2;
    while taken.contains(&member) {
        member = join(dir, &format!("{} ({}){}", stem, n, ext));
        n += 1;
    }
    member
}

/// Whether files added to this archive need a password, and checks it.
fn check_password(archive: &Path, password: &str) -> Result<bool, ArchiveError> {
    let mut zip = zipfile::open(archive)?;
    let infos = zipfile::infos(&mut zip)?;
    let Some(info) = infos.iter().find(|i| i.encrypted && !i.is_dir) else {
        return Ok(false);
    };
    if password.is_empty() {
        return Err(ArchiveError::NeedPassword);
    }
    let mut first = [0];
    zipfile::entry(&mut zip, info, password)?
        .read(&mut first)
        .map_err(|_| ArchiveError::NeedPassword)?;
    Ok(true)
}

/// Copies `items` into the folder `dir` of the archive. Returns the new
/// members; names already there are numbered, never replaced.
pub fn add(
    archive: &Path,
    dir: &str,
    items: &[PathBuf],
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<Vec<String>, ArchiveError> {
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let password = if check_password(archive, password)? {
        password
    } else {
        ""
    };
    let real = fs::canonicalize(archive).map_err(failed)?;
    let mut taken = names(archive)?;
    let mut planned = Vec::new();
    for item in items {
        // Adding a folder that holds the archive would never end.
        if fs::canonicalize(item).is_ok_and(|p| real.starts_with(p)) {
            return Err(failed(Message::key(MessageKey::ArchiveErrorIntoItself)));
        }
        let name = item
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| zipfile::not_unicode(item))?;
        let meta = fs::symlink_metadata(item).map_err(failed)?;
        let member = free_name(dir, name, meta.is_dir(), &taken);
        taken.insert(member.clone());
        planned.push((item, member));
    }
    rewrite(archive, cancelled, &|m| Some(m.to_string()), |zip| {
        planned
            .iter()
            .try_for_each(|(item, member)| zipfile::add(zip, item, member, password, cancelled))
    })?;
    Ok(planned.into_iter().map(|(_, m)| m).collect())
}

/// Makes an empty folder or file.
pub fn create(
    archive: &Path,
    dir: &str,
    name: &str,
    is_dir: bool,
    password: &str,
) -> Result<String, ArchiveError> {
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let encrypt = !is_dir && check_password(archive, password)?;
    let member = join(dir, name);
    if names(archive)?.contains(&member) {
        return Err(exists_error(name));
    }
    rewrite(archive, &|| false, &|m| Some(m.to_string()), |zip| {
        if is_dir {
            return folder_entry(zip, &member);
        }
        let mut options = SimpleFileOptions::default();
        if encrypt {
            options = options.with_aes_encryption(::zip::AesMode::Aes256, password);
        }
        zip.start_file(member.as_str(), options).map_err(failed)
    })?;
    Ok(member)
}

/// Puts the contents of `from` back as `member`, after it was edited.
pub fn replace(
    archive: &Path,
    member: &str,
    from: &Path,
    password: &str,
) -> Result<(), ArchiveError> {
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut zip = zipfile::open(archive)?;
    let infos = zipfile::infos(&mut zip)?;
    let info = infos
        .iter()
        .find(|i| i.member == member && !i.is_dir)
        .ok_or_else(not_found)?;
    let password = if info.encrypted {
        check_password(archive, password)?;
        password
    } else {
        ""
    };
    rewrite(
        archive,
        &|| false,
        &|m| (m != member).then(|| m.to_string()),
        |zip| zipfile::add_one(zip, from, member, password, &|| false),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sandbox(tag: &str, password: &str) -> (PathBuf, PathBuf) {
        let d = std::env::temp_dir().join(format!("loaf-zipedit-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("src/demo/sub")).unwrap();
        fs::write(d.join("src/demo/a.txt"), b"first").unwrap();
        fs::write(d.join("src/demo/sub/b.txt"), b"second").unwrap();
        let arch = d.join("a.zip");
        zipfile::compress(
            &arch,
            &d.join("src"),
            &[d.join("src/demo")],
            password,
            &|| false,
        )
        .unwrap();
        (d, arch)
    }

    fn read(d: &Path, arch: &Path, member: &str, password: &str) -> Vec<u8> {
        let out = d.join("out");
        let _ = fs::remove_dir_all(&out);
        zipfile::extract(arch, &out, None, password, &|| false).unwrap();
        fs::read(out.join(member)).unwrap()
    }

    fn has(arch: &Path, member: &str) -> bool {
        names(arch).unwrap().contains(member)
    }

    #[test]
    fn rename_remove_add_and_create() {
        let (d, arch) = sandbox("all", "");
        assert_eq!(
            rename(&arch, "demo/sub", "moved", &|| false).unwrap(),
            "demo/moved"
        );
        assert!(has(&arch, "demo/moved/b.txt") && !has(&arch, "demo/sub"));
        assert!(rename(&arch, "demo/a.txt", "moved", &|| false).is_err());

        remove(&arch, &["demo/moved/b.txt".into()], &|| false).unwrap();
        assert!(has(&arch, "demo/moved") && !has(&arch, "demo/moved/b.txt"));

        let added = add(&arch, "demo", &[d.join("src/demo/a.txt")], "", &|| false).unwrap();
        assert_eq!(added, ["demo/a (2).txt"]);
        assert_eq!(read(&d, &arch, "demo/a (2).txt", ""), b"first");

        create(&arch, "demo", "new", true, "").unwrap();
        assert!(has(&arch, "demo/new"));
        assert!(create(&arch, "demo", "new", true, "").is_err());

        let made = fingerprint(&arch, &added).unwrap();
        replace(&arch, &added[0], &d.join("src/demo/sub/b.txt"), "").unwrap();
        assert!(remove_unchanged(&arch, &added, &made, &|| false).is_err());
        assert!(has(&arch, &added[0]));

        fs::write(d.join("edited"), b"changed").unwrap();
        replace(&arch, "demo/a.txt", &d.join("edited"), "").unwrap();
        assert_eq!(read(&d, &arch, "demo/a.txt", ""), b"changed");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn encrypted_entries_survive_and_new_ones_match() {
        let (d, arch) = sandbox("aes", "hunter2");
        rename(&arch, "demo/a.txt", "z.txt", &|| false).unwrap();
        assert_eq!(read(&d, &arch, "demo/z.txt", "hunter2"), b"first");
        let item = d.join("src/demo/sub/b.txt");
        for wrong in ["", "nope"] {
            assert_eq!(
                add(&arch, "", std::slice::from_ref(&item), wrong, &|| false),
                Err(ArchiveError::NeedPassword)
            );
        }
        add(&arch, "", &[item], "hunter2", &|| false).unwrap();
        assert_eq!(read(&d, &arch, "b.txt", "hunter2"), b"second");
        assert_eq!(
            zipfile::extract(&arch, &d.join("no"), None, "", &|| false),
            Err(ArchiveError::NeedPassword)
        );
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_cancelled_change_leaves_the_archive_alone() {
        let (d, arch) = sandbox("cancel", "");
        let before = fs::read(&arch).unwrap();
        assert_eq!(
            remove(&arch, &["demo/a.txt".into()], &|| true),
            Err(ArchiveError::Cancelled)
        );
        assert_eq!(fs::read(&arch).unwrap(), before);
        assert!(add(&arch, "", std::slice::from_ref(&d), "", &|| false).is_err());
        assert_eq!(fs::read_dir(&d).unwrap().count(), 2);
        fs::remove_dir_all(&d).unwrap();
    }
}
