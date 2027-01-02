//! Zip creation, extraction and listing inside Loaf, so zip files need no
//! external tool. Archives using a method this cannot decode are reported by
//! `can_read` and left to the command line tools.

use crate::archive::{clean_member, ArchiveError, Entry};
use crate::message::{Message, MessageKey};
use ::zip::extra_fields::ExtraField;
use ::zip::result::ZipError;
use ::zip::{AesMode, CompressionMethod, DateTime, ZipArchive, ZipWriter};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, BufWriter, Read, Seek, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Sizes from here on need zip64 records, with room for deflate overhead.
const LARGE_FILE: u64 = 0xF000_0000;
const CHUNK: usize = 128 * 1024;

pub(crate) type Reader = ZipArchive<BufReader<File>>;

pub(crate) fn failed(e: impl std::fmt::Display) -> ArchiveError {
    ArchiveError::Failed(e.to_string())
}

pub(crate) fn open(archive: &Path) -> Result<Reader, ArchiveError> {
    let file = File::open(archive).map_err(failed)?;
    ZipArchive::new(BufReader::new(file)).map_err(failed)
}

/// Whether every entry can be decoded here. False for split archives, files
/// that are not really zips, and methods such as deflate64 or lzma.
pub fn can_read(archive: &Path) -> bool {
    let Ok(zip) = open(archive) else {
        return false;
    };
    (0..zip.len()).all(|i| {
        zip.by_index_data(i).is_ok_and(|e| {
            matches!(
                e.compression(),
                CompressionMethod::Stored | CompressionMethod::Deflated
            )
        })
    })
}

const MAX_UNPACK_BYTES: u64 = 16 * 1024 * 1024 * 1024;

/// Copies in chunks so a long file can be cancelled or paused midway.
pub(crate) fn copy(
    from: &mut dyn Read,
    to: &mut dyn Write,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    copy_limited(from, to, cancelled, None)
}

fn copy_limited(
    from: &mut dyn Read,
    to: &mut dyn Write,
    cancelled: &dyn Fn() -> bool,
    mut budget: Option<&mut u64>,
) -> Result<(), ArchiveError> {
    let mut buf = vec![0; CHUNK];
    loop {
        if cancelled() {
            return Err(ArchiveError::Cancelled);
        }
        match from.read(&mut buf) {
            Ok(0) => return Ok(()),
            Ok(n) => {
                if let Some(rem) = budget.as_deref_mut() {
                    if (n as u64) > *rem {
                        return Err(failed("archive exceeds maximum extracted size"));
                    }
                    *rem -= n as u64;
                }
                to.write_all(&buf[..n]).map_err(failed)?;
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(failed(e)),
        }
    }
}

/// Zip's own timestamps are local wall clock time.
fn to_dos_time(secs: i64) -> Option<DateTime> {
    let t = secs as libc::time_t;
    // SAFETY: localtime_r only writes into `tm`, which is plain data.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&t, &mut tm) }.is_null() {
        return None;
    }
    DateTime::from_date_and_time(
        u16::try_from(tm.tm_year + 1900).ok()?,
        (tm.tm_mon + 1) as u8,
        tm.tm_mday as u8,
        tm.tm_hour as u8,
        tm.tm_min as u8,
        tm.tm_sec as u8,
    )
    .ok()
}

fn from_dos_time(d: DateTime) -> Option<SystemTime> {
    // SAFETY: an all-zero `tm` is valid and mktime only reads and normalises it.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    tm.tm_year = i32::from(d.year()) - 1900;
    tm.tm_mon = i32::from(d.month()) - 1;
    tm.tm_mday = d.day().into();
    tm.tm_hour = d.hour().into();
    tm.tm_min = d.minute().into();
    tm.tm_sec = d.second().into();
    tm.tm_isdst = -1;
    let secs = unsafe { libc::mktime(&mut tm) };
    u64::try_from(secs)
        .ok()
        .map(|s| UNIX_EPOCH + Duration::from_secs(s))
}

fn options<'a>(meta: &fs::Metadata, password: &'a str) -> Result<SimpleOptions<'a>, ArchiveError> {
    let mut o = SimpleOptions::default()
        .compression_method(CompressionMethod::Deflated)
        .unix_permissions(meta.mode() & 0o777)
        .large_file(meta.len() >= LARGE_FILE);
    if let Some(t) = to_dos_time(meta.mtime()) {
        o = o.last_modified_time(t);
    }
    if let Ok(t) = u32::try_from(meta.mtime()) {
        o = o
            .with_extended_timestamp(Some(t), None, None)
            .map_err(failed)?;
    }
    if !password.is_empty() && meta.is_file() {
        o = o.with_aes_encryption(AesMode::Aes256, password);
    }
    Ok(o)
}

type SimpleOptions<'a> = ::zip::write::FileOptions<'a, 'a, ::zip::write::ExtendedFileOptions>;

pub(crate) fn add<W: Write + Seek>(
    zip: &mut ZipWriter<W>,
    path: &Path,
    name: &str,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    add_one(zip, path, name, password, cancelled)?;
    if fs::symlink_metadata(path).map_err(failed)?.is_dir() {
        let mut children: Vec<_> = fs::read_dir(path)
            .map_err(failed)?
            .collect::<io::Result<_>>()
            .map_err(failed)?;
        children.sort_by_key(|c| c.file_name());
        for child in children {
            let path = child.path();
            let file_name = child.file_name();
            let file_name = file_name.to_str().ok_or_else(|| not_unicode(&path))?;
            add(
                zip,
                &path,
                &format!("{}/{}", name, file_name),
                password,
                cancelled,
            )?;
        }
    }
    Ok(())
}

/// Adds one path: a folder goes in without its contents.
pub(crate) fn add_one<W: Write + Seek>(
    zip: &mut ZipWriter<W>,
    path: &Path,
    name: &str,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    if cancelled() {
        return Err(ArchiveError::Cancelled);
    }
    let meta = fs::symlink_metadata(path).map_err(failed)?;
    let kind = meta.file_type();
    if kind.is_symlink() {
        let target = fs::read_link(path).map_err(failed)?;
        let target = target.to_str().ok_or_else(|| not_unicode(path))?;
        zip.add_symlink(name, target, options(&meta, "")?)
            .map_err(failed)?;
    } else if kind.is_dir() {
        zip.add_directory(name, options(&meta, "")?)
            .map_err(failed)?;
    } else if kind.is_file() {
        // Sockets and pipes are skipped: reading a pipe would never end.
        let mut file = File::open(path).map_err(failed)?;
        zip.start_file(name, options(&meta, password)?)
            .map_err(failed)?;
        copy(&mut file, zip, cancelled)?;
    }
    Ok(())
}

pub(crate) fn not_unicode(path: &Path) -> ArchiveError {
    failed(format!(
        "{}: name is not valid UTF-8",
        path.to_string_lossy()
    ))
}

/// Writes `items` (all inside `parent`) into a new zip, AES-256 encrypted
/// when a password is given.
pub fn compress(
    archive: &Path,
    parent: &Path,
    items: &[PathBuf],
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let file = File::create(archive).map_err(failed)?;
    let mut zip = ZipWriter::new(BufWriter::new(file));
    let result = (|| {
        for item in items {
            let rel = item
                .strip_prefix(parent)
                .ok()
                .or_else(|| item.file_name().map(Path::new))
                .and_then(Path::to_str)
                .ok_or_else(|| not_unicode(item))?;
            add(&mut zip, item, rel, password, cancelled)?;
        }
        Ok(())
    })();
    let result = result.and_then(|()| {
        zip.finish().map_err(failed)?.into_inner().map_err(failed)?;
        Ok(())
    });
    if result.is_err() {
        let _ = fs::remove_file(archive);
    }
    result
}

pub(crate) struct Info {
    pub(crate) index: usize,
    pub(crate) member: String,
    pub(crate) is_dir: bool,
    pub(crate) is_symlink: bool,
    pub(crate) encrypted: bool,
    pub(crate) size: u64,
    pub(crate) crc: u32,
    pub(crate) mode: Option<u32>,
    /// To two seconds; files get the exact time when they are opened.
    pub(crate) modified: Option<SystemTime>,
    dos: Option<DateTime>,
}

/// Reads the central directory; no password is needed for this.
pub(crate) fn infos(zip: &mut Reader) -> Result<Vec<Info>, ArchiveError> {
    (0..zip.len())
        .map(|index| {
            let e = zip.by_index_data(index).map_err(failed)?;
            let dos = e.last_modified();
            Ok(Info {
                index,
                member: clean_member(&e.name().map_err(failed)?),
                is_dir: e.is_dir(),
                is_symlink: e.is_symlink(),
                encrypted: e.encrypted(),
                size: e.size(),
                crc: e.crc32(),
                mode: e.unix_mode(),
                modified: dos.and_then(from_dos_time),
                dos,
            })
        })
        .collect()
}

/// Whether extracting `archive` would leave a link out, or it cannot be told.
pub(crate) fn loses_links(archive: &Path) -> bool {
    let Ok(mut zip) = open(archive) else {
        return true;
    };
    let Ok(all) = infos(&mut zip) else {
        return true;
    };
    all.iter().filter(|i| i.is_symlink).any(|info| {
        let (Ok(to), Ok(rel)) = (link_target(&mut zip, info, ""), safe_relative(&info.member))
        else {
            return true;
        };
        !link_stays_inside(&rel, Path::new(&to))
    })
}

pub fn list(archive: &Path) -> Result<Vec<Entry>, ArchiveError> {
    let mut zip = open(archive)?;
    Ok(infos(&mut zip)?
        .into_iter()
        .filter(|i| !i.member.is_empty())
        .map(|i| Entry {
            path: i.member,
            is_dir: i.is_dir,
            size: i.size,
            modified: i.dos.map_or_else(String::new, |d| {
                format!(
                    "{:04}-{:02}-{:02} {:02}:{:02}:{:02}",
                    d.year(),
                    d.month(),
                    d.day(),
                    d.hour(),
                    d.minute(),
                    d.second()
                )
            }),
        })
        .collect())
}

/// The path below the target for `member`, or an error if it would land
/// outside it.
pub(crate) fn safe_relative(member: &str) -> Result<PathBuf, ArchiveError> {
    let mut out = PathBuf::new();
    for part in Path::new(member).components() {
        match part {
            Component::Normal(p) => out.push(p),
            Component::CurDir => {}
            _ => return Err(failed(format!("{}: unsafe path in archive", member))),
        }
    }
    Ok(out)
}

/// Creates the folders leading to `rel`, refusing to pass through a link.
pub(crate) fn make_parents(target: &Path, rel: &Path) -> Result<PathBuf, ArchiveError> {
    let mut at = target.to_path_buf();
    let mut parts = rel.components().peekable();
    while let Some(part) = parts.next() {
        at.push(part);
        if parts.peek().is_none() {
            break;
        }
        match fs::symlink_metadata(&at) {
            Ok(m) if m.is_dir() => {}
            Ok(_) => return Err(failed(format!("{}: not a folder", at.display()))),
            Err(_) => fs::create_dir(&at).map_err(failed)?,
        }
    }
    Ok(at)
}

/// Whether a link at `rel` pointing to `to` stays inside the extracted tree.
pub(crate) fn link_stays_inside(rel: &Path, to: &Path) -> bool {
    let mut depth = rel.components().count().saturating_sub(1);
    to.components().all(|part| match part {
        Component::Normal(_) => {
            depth += 1;
            true
        }
        Component::CurDir => true,
        Component::ParentDir => depth.checked_sub(1).map(|d| depth = d).is_some(),
        _ => false,
    })
}

fn read_error(e: ZipError) -> ArchiveError {
    match e {
        ZipError::InvalidPassword => ArchiveError::NeedPassword,
        other => failed(other),
    }
}

/// Extracts into `target`. With `member`, only that file or folder.
pub fn extract(
    archive: &Path,
    target: &Path,
    members: Option<&[String]>,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let mut zip = open(archive)?;
    let mut wanted = infos(&mut zip)?;
    wanted.retain(|i| {
        !i.member.is_empty()
            && members.is_none_or(|list| {
                list.iter().any(|m| {
                    i.member
                        .strip_prefix(m.as_str())
                        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
                })
            })
    });
    if members.is_some() && wanted.is_empty() {
        return Err(failed(Message::key(MessageKey::ArchiveErrorNotFound)));
    }
    // Ask for the password before anything is written.
    if password.is_empty() && wanted.iter().any(|i| i.encrypted) {
        return Err(ArchiveError::NeedPassword);
    }
    fs::create_dir_all(target).map_err(failed)?;
    let mut links = Vec::new();
    let mut folders = Vec::new();
    let mut remaining_budget = MAX_UNPACK_BYTES;
    for info in wanted {
        if cancelled() {
            return Err(ArchiveError::Cancelled);
        }
        let rel = safe_relative(&info.member)?;
        let out = make_parents(target, &rel)?;
        if info.is_dir {
            make_folder(&out)?;
            folders.push((out, info.mode, info.modified));
        } else if info.is_symlink {
            links.push((rel, link_target(&mut zip, &info, password)?));
        } else {
            if info.size > remaining_budget {
                return Err(failed("archive exceeds maximum extracted size"));
            }
            write_file_limited(
                &mut zip,
                &info,
                &out,
                password,
                cancelled,
                Some(&mut remaining_budget),
            )?;
        }
    }
    make_links(target, links)?;
    finish_folders(folders);
    Ok(())
}

pub(crate) fn make_folder(out: &Path) -> Result<(), ArchiveError> {
    if fs::symlink_metadata(out).is_ok_and(|m| m.is_dir()) {
        return Ok(());
    }
    fs::create_dir(out).map_err(failed)
}

pub(crate) fn entry<'a>(
    zip: &'a mut Reader,
    info: &Info,
    password: &str,
) -> Result<::zip::read::ZipFile<'a, BufReader<File>>, ArchiveError> {
    if info.encrypted {
        zip.by_index_decrypt(info.index, password.as_bytes())
    } else {
        zip.by_index(info.index)
    }
    .map_err(read_error)
}

/// A wrong password can pass the first check and only show up as corrupt data.
fn bad_data(info: &Info, e: ArchiveError) -> ArchiveError {
    match e {
        ArchiveError::Failed(_) if info.encrypted => ArchiveError::NeedPassword,
        other => other,
    }
}

pub(crate) fn link_target(
    zip: &mut Reader,
    info: &Info,
    password: &str,
) -> Result<String, ArchiveError> {
    let mut to = String::new();
    entry(zip, info, password)?
        .read_to_string(&mut to)
        .map_err(failed)
        .map_err(|e| bad_data(info, e))?;
    Ok(to)
}

/// Writes one file entry to `out`, replacing what is there.
pub(crate) fn write_file(
    zip: &mut Reader,
    info: &Info,
    out: &Path,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    write_file_limited(zip, info, out, password, cancelled, None)
}

fn write_file_limited(
    zip: &mut Reader,
    info: &Info,
    out: &Path,
    password: &str,
    cancelled: &dyn Fn() -> bool,
    budget: Option<&mut u64>,
) -> Result<(), ArchiveError> {
    let mut entry = entry(zip, info, password)?;
    let exact = entry.extra_data_fields().find_map(|f| match f {
        ExtraField::ExtendedTimestamp(t) => t.mod_time(),
        _ => None,
    });
    if fs::symlink_metadata(out).is_ok() {
        fs::remove_file(out).map_err(failed)?;
    }
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(info.mode.map_or(0o666, |m| m & 0o777 | 0o200))
        .open(out)
        .map_err(failed)?;
    if let Err(e) = copy_limited(&mut entry, &mut file, cancelled, budget) {
        let _ = fs::remove_file(out);
        return Err(bad_data(info, e));
    }
    let exact = exact.map(|t| UNIX_EPOCH + Duration::from_secs(t.into()));
    if let Some(t) = exact.or(info.modified) {
        let _ = file.set_modified(t);
    }
    Ok(())
}

/// Links come last so no file is ever written through one. Links leading out
/// of the extracted tree are left out.
pub(crate) fn make_links(target: &Path, links: Vec<(PathBuf, String)>) -> Result<(), ArchiveError> {
    for (rel, to) in links {
        if !link_stays_inside(&rel, Path::new(&to)) {
            continue;
        }
        let out = make_parents(target, &rel)?;
        if fs::symlink_metadata(&out).is_ok() {
            fs::remove_file(&out).map_err(failed)?;
        }
        std::os::unix::fs::symlink(&to, &out).map_err(failed)?;
    }
    Ok(())
}

/// Deepest first, after their contents stopped changing them.
pub(crate) fn finish_folders(mut folders: Vec<(PathBuf, Option<u32>, Option<SystemTime>)>) {
    folders.sort_by_key(|(p, ..)| std::cmp::Reverse(p.components().count()));
    for (path, mode, modified) in folders {
        if let (Some(t), Ok(dir)) = (modified, File::open(&path)) {
            let _ = dir.set_modified(t);
        }
        if let Some(m) = mode {
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(m & 0o777 | 0o700));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ::zip::write::SimpleFileOptions;

    fn sandbox(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-zip-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("src/demo/empty")).unwrap();
        d
    }

    #[test]
    fn round_trip_keeps_modes_times_links_and_members() {
        let d = sandbox("round");
        let demo = d.join("src/demo");
        fs::write(demo.join("run.sh"), b"#!/bin/sh\n").unwrap();
        fs::set_permissions(demo.join("run.sh"), fs::Permissions::from_mode(0o755)).unwrap();
        let when = UNIX_EPOCH + Duration::from_secs(1_600_000_001);
        File::open(demo.join("run.sh"))
            .unwrap()
            .set_modified(when)
            .unwrap();
        std::os::unix::fs::symlink("run.sh", demo.join("link")).unwrap();
        std::os::unix::fs::symlink("../../outside", demo.join("escape")).unwrap();
        let arch = d.join("a.zip");
        compress(&arch, &d.join("src"), &[demo], "", &|| false).unwrap();
        assert!(can_read(&arch));

        let out = d.join("out");
        extract(&arch, &out, None, "", &|| false).unwrap();
        let script = fs::metadata(out.join("demo/run.sh")).unwrap();
        assert_eq!(script.permissions().mode() & 0o777, 0o755);
        assert_eq!(script.modified().unwrap(), when);
        assert_eq!(
            fs::read_link(out.join("demo/link")).unwrap(),
            Path::new("run.sh")
        );
        assert!(fs::symlink_metadata(out.join("demo/escape")).is_err());
        assert!(out.join("demo/empty").is_dir());

        let one = d.join("one");
        extract(&arch, &one, Some(&["demo/run.sh".to_string()]), "", &|| {
            false
        })
        .unwrap();
        assert!(one.join("demo/run.sh").is_file());
        assert!(!one.join("demo/link").exists());
        assert!(extract(&arch, &one, Some(&["demo/nope".to_string()]), "", &|| false).is_err());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn password_is_required_and_checked() {
        let d = sandbox("pw");
        fs::write(d.join("src/demo/secret.txt"), b"top secret").unwrap();
        let arch = d.join("s.zip");
        compress(
            &arch,
            &d.join("src"),
            &[d.join("src/demo")],
            "hunter2",
            &|| false,
        )
        .unwrap();
        assert_eq!(
            extract(&arch, &d.join("none"), None, "", &|| false),
            Err(ArchiveError::NeedPassword)
        );
        assert!(!d.join("none").exists());
        assert_eq!(
            extract(&arch, &d.join("bad"), None, "wrong", &|| false),
            Err(ArchiveError::NeedPassword)
        );
        extract(&arch, &d.join("good"), None, "hunter2", &|| false).unwrap();
        assert_eq!(
            fs::read(d.join("good/demo/secret.txt")).unwrap(),
            b"top secret"
        );
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn hostile_member_names_stay_inside() {
        let d = sandbox("slip");
        let arch = d.join("evil.zip");
        let mut zip = ZipWriter::new(File::create(&arch).unwrap());
        zip.start_file("../escaped.txt", SimpleFileOptions::default())
            .unwrap();
        zip.write_all(b"x").unwrap();
        zip.finish().unwrap();
        assert!(extract(&arch, &d.join("out"), None, "", &|| false).is_err());
        assert!(!d.join("escaped.txt").exists());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn cancelling_removes_the_half_written_archive() {
        let d = sandbox("cancel");
        fs::write(d.join("src/demo/a"), vec![7; CHUNK * 4]).unwrap();
        let arch = d.join("c.zip");
        let calls = std::cell::Cell::new(0);
        let stop = || {
            calls.set(calls.get() + 1);
            calls.get() > 4
        };
        assert_eq!(
            compress(&arch, &d.join("src"), &[d.join("src/demo")], "", &stop),
            Err(ArchiveError::Cancelled)
        );
        assert!(!arch.exists());
        fs::remove_dir_all(&d).unwrap();
    }
}
