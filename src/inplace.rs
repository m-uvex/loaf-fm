//! Delete-as-you-go: frees finished parts while zipping and unzipping, with a
//! journal on disk so an interrupted run picks up where it left off.
//!
//! Nothing is freed before what replaces it is on disk: extraction syncs the
//! new files, records them, then punches their bytes out of the archive;
//! compression finishes the zip, reads the new entries back, saves the central
//! directory, then deletes the sources.

use crate::archive::{self, ArchiveError};
use crate::message::{Message, MessageKey};
use crate::zipfile::{self, failed};
use crate::{fsops, util};
use ::zip::{ZipArchive, ZipWriter};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// How much finishes before it is committed and freed.
const BATCH_BYTES: u64 = 64 * 1024 * 1024;
const BATCH_ENTRIES: usize = 256;

#[derive(Serialize, Deserialize, Clone, Debug)]
pub enum Task {
    Extract {
        archive: PathBuf,
        inode: u64,
        size: u64,
        into_subfolder: bool,
        dest: PathBuf,
        /// Top level names in the archive and what they are called in `dest`.
        names: BTreeMap<String, String>,
        done: BTreeSet<usize>,
    },
    Compress {
        archive: PathBuf,
        inode: u64,
        parent: PathBuf,
        items: Vec<PathBuf>,
        /// Exact files and their names in the zip, used instead of `items`
        /// when an extraction is undone.
        #[serde(default)]
        entries: Vec<(PathBuf, String)>,
        #[serde(default)]
        encrypted: bool,
    },
    Transfer {
        moving: bool,
        dest: PathBuf,
        items: Vec<crate::transfer::Item>,
    },
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct Saved {
    task: Task,
    /// Stopped by the user or by an error: not restarted on its own.
    stopped: bool,
}

/// What goes into a zip.
pub enum Sources<'a> {
    /// Items inside `parent`, with everything below them.
    Items(&'a [PathBuf]),
    /// Exactly these paths under these names.
    Entries(&'a [(PathBuf, String)]),
}

/// What an extraction made: the top level paths, and every path with the name
/// it had in the zip, so it can be packed again.
#[derive(Debug, PartialEq)]
pub struct Extracted {
    pub paths: Vec<PathBuf>,
    pub entries: Vec<(PathBuf, String)>,
}

/// A job file, locked so two windows never run the same job.
pub struct Job {
    path: PathBuf,
    saved: Saved,
    _lock: File,
}

pub fn jobs_dir() -> PathBuf {
    // Tests run the real operations: keep them out of the user's jobs.
    if cfg!(test) {
        return std::env::temp_dir().join(format!("loaf-test-jobs-{}", std::process::id()));
    }
    std::env::var_os("XDG_STATE_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| util::home().join(".local/state"))
        .join("loaf/jobs")
}

pub(crate) fn lock(path: &Path) -> Option<File> {
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path.with_extension("lock"))
        .ok()?;
    // SAFETY: the descriptor stays open for as long as the lock is held.
    let locked = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0;
    locked.then_some(file)
}

/// Replaces `path` in one step, so a crash leaves the old or the new content.
pub(crate) fn write_atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    let tmp = path.with_extension("tmp");
    let mut file = File::create(&tmp)?;
    file.write_all(data)?;
    file.sync_all()?;
    fs::rename(&tmp, path)?;
    File::open(path.parent().unwrap_or(Path::new("/")))?.sync_all()
}

impl Job {
    pub(crate) fn create(dir: &Path, task: Task) -> Result<Job, ArchiveError> {
        fs::create_dir_all(dir).map_err(failed)?;
        let stamp = std::time::UNIX_EPOCH.elapsed().map_or(0, |d| d.as_nanos());
        let path = dir.join(format!("{}-{}.json", stamp, std::process::id()));
        let lock = lock(&path).ok_or_else(|| failed("job is already running"))?;
        let job = Job {
            path,
            saved: Saved {
                task,
                stopped: false,
            },
            _lock: lock,
        };
        job.save()?;
        Ok(job)
    }

    fn load(path: PathBuf) -> Option<Job> {
        let lock = lock(&path)?;
        let saved = serde_json::from_slice(&fs::read(&path).ok()?).ok()?;
        Some(Job {
            path,
            saved,
            _lock: lock,
        })
    }

    fn save(&self) -> Result<(), ArchiveError> {
        let data = serde_json::to_vec(&self.saved).map_err(failed)?;
        write_atomic(&self.path, &data).map_err(failed)
    }

    pub(crate) fn remove(self) {
        for ext in ["json", "tail", "tmp", "lock"] {
            let _ = fs::remove_file(self.path.with_extension(ext));
        }
    }

    pub(crate) fn set_items(&mut self, new: &[crate::transfer::Item]) -> Result<(), ArchiveError> {
        if let Task::Transfer { items, .. } = &mut self.saved.task {
            *items = new.to_vec();
        }
        self.save()
    }

    /// A name unique to this job, for its temporary files.
    pub(crate) fn id(&self) -> String {
        self.path
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default()
    }

    pub fn task(&self) -> &Task {
        &self.saved.task
    }

    /// Whether the archive on disk is still the file this job was working on.
    /// False while its drive is missing, or if something else took its name.
    pub fn still_matches(&self) -> bool {
        match &self.saved.task {
            Task::Extract {
                archive,
                inode,
                size,
                ..
            } => fs::metadata(archive).is_ok_and(|m| m.ino() == *inode && m.len() == *size),
            Task::Compress { archive, inode, .. } => {
                fs::metadata(archive).is_ok_and(|m| m.ino() == *inode)
            }
            // Both ends have to be there: a source's drive may be unplugged.
            Task::Transfer { dest, items, .. } => {
                dest.is_dir()
                    && items
                        .iter()
                        .filter(|i| !i.done)
                        .all(|i| i.from.parent().is_some_and(Path::is_dir))
            }
        }
    }
}

fn all_jobs(dir: &Path) -> Vec<Job> {
    let Ok(read) = fs::read_dir(dir) else {
        return Vec::new();
    };
    read.flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .filter_map(Job::load)
        .collect()
}

/// Whether an unfinished run has already freed parts of `archive`, so only
/// continuing it can get the rest out.
pub fn has_job(dir: &Path, archive: &Path) -> bool {
    all_jobs(dir).iter().any(|j| {
        matches!(j.task(), Task::Extract { archive: a, .. } if a == archive) && j.still_matches()
    })
}

/// Jobs that were cut off by a crash, power loss or shutdown.
pub fn interrupted(dir: &Path) -> Vec<Job> {
    all_jobs(dir)
        .into_iter()
        .filter(|j| !j.saved.stopped)
        .collect()
}

fn punch(file: &File, from: u64, len: u64) -> io::Result<()> {
    let mode = libc::FALLOC_FL_PUNCH_HOLE | libc::FALLOC_FL_KEEP_SIZE;
    // SAFETY: plain syscall on an open descriptor.
    let done = unsafe {
        libc::fallocate(
            file.as_raw_fd(),
            mode,
            from as libc::off_t,
            len as libc::off_t,
        )
    };
    if done == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

/// Whether the drive holding `dir` can give back part of a file. FAT and
/// exFAT drives cannot.
fn can_punch(dir: &Path) -> bool {
    let probe = dir.join(format!(".loaf-probe-{}", std::process::id()));
    let works = (|| {
        let mut file = File::create(&probe)?;
        file.write_all(&[1; 8192])?;
        punch(&file, 0, 4096)
    })()
    .is_ok();
    let _ = fs::remove_file(&probe);
    works
}

/// Whether `archive` can be extracted while being freed. It must be a zip
/// Loaf reads itself, writable, with no other hard link to it.
pub fn can_extract(archive: &Path) -> bool {
    archive::kind_of(archive) == Some(archive::Kind::Zip)
        && zipfile::can_read(archive)
        && fs::metadata(archive).is_ok_and(|m| m.nlink() == 1)
        && OpenOptions::new().write(true).open(archive).is_ok()
        && can_punch(archive.parent().unwrap_or(Path::new("/")))
        && !zipfile::loses_links(archive)
}

/// Whether a link under `items` leads out of `parent`. Extracting would leave
/// it out, so such a run has to keep its sources.
pub fn links_leave(parent: &Path, items: &[PathBuf]) -> bool {
    items.iter().any(|item| {
        let name = item.strip_prefix(parent).ok().and_then(Path::to_str);
        let mut all = Vec::new();
        if name.is_none_or(|n| walk(item, n.to_string(), &mut all).is_err()) {
            return true;
        }
        all.iter().any(|(path, name)| {
            fs::read_link(path).is_ok_and(|to| !zipfile::link_stays_inside(Path::new(name), &to))
        })
    })
}

/// Removes `path` if it holds nothing but empty folders.
fn drop_empty(path: &Path) {
    if fs::symlink_metadata(path).is_ok_and(|m| m.is_dir()) {
        for entry in fs::read_dir(path).into_iter().flatten().flatten() {
            drop_empty(&entry.path());
        }
        let _ = fs::remove_dir(path);
    }
}

fn top(member: &str) -> &str {
    member.split('/').next().unwrap_or(member)
}

/// Picks where everything lands before anything is written, so a resumed run
/// writes to the same place. Nothing existing is overwritten.
fn destination(
    archive: &Path,
    into_subfolder: bool,
    infos: &[zipfile::Info],
) -> Result<(PathBuf, BTreeMap<String, String>), ArchiveError> {
    let parent = archive.parent().unwrap_or(Path::new("/"));
    let tops: BTreeSet<&str> = infos
        .iter()
        .map(|i| top(&i.member))
        .filter(|t| !t.is_empty())
        .collect();
    let single_folder = tops.len() == 1 && infos.iter().any(|i| i.member.contains('/') || i.is_dir);
    if into_subfolder && !single_folder {
        let dest = fsops::unique_name(parent, &archive::base_name(archive));
        fs::create_dir(&dest).map_err(failed)?;
        return Ok((dest, BTreeMap::new()));
    }
    let mut names = BTreeMap::new();
    let mut taken: BTreeSet<String> = BTreeSet::new();
    for name in tops {
        let mut free = fsops::unique_name(parent, name);
        let mut n = 2;
        while free
            .file_name()
            .is_some_and(|f| taken.contains(&*f.to_string_lossy()))
        {
            free = fsops::unique_name(parent, &format!("{} ({})", name, n));
            n += 1;
        }
        let free = free
            .file_name()
            .map(|f| f.to_string_lossy().to_string())
            .unwrap_or_else(|| name.to_string());
        taken.insert(free.clone());
        names.insert(name.to_string(), free);
    }
    Ok((parent.to_path_buf(), names))
}

fn renamed(member: &str, names: &BTreeMap<String, String>) -> String {
    let first = top(member);
    match names.get(first) {
        Some(new) => format!("{}{}", new, &member[first.len()..]),
        None => member.to_string(),
    }
}

fn created(dest: &Path, names: &BTreeMap<String, String>) -> Vec<PathBuf> {
    if names.is_empty() {
        vec![dest.to_path_buf()]
    } else {
        names.values().map(|n| dest.join(n)).collect()
    }
}

/// Extracts `archive` next to itself, freeing it as files come out, and
/// deletes it at the end. An earlier unfinished run of it is continued.
pub fn extract(
    dir: &Path,
    archive: &Path,
    into_subfolder: bool,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<Extracted, ArchiveError> {
    let meta = fs::metadata(archive).map_err(failed)?;
    let mut zip = zipfile::open(archive)?;
    let infos = zipfile::infos(&mut zip)?;
    if password.is_empty() && infos.iter().any(|i| i.encrypted) {
        return Err(ArchiveError::NeedPassword);
    }
    // Reject the whole archive before any of it is freed.
    for info in &infos {
        zipfile::safe_relative(&info.member)?;
    }
    let earlier = all_jobs(dir).into_iter().find(|j| {
        matches!(j.task(), Task::Extract { archive: a, inode, size, .. }
            if a == archive && *inode == meta.ino() && *size == meta.len())
    });
    let mut job = match earlier {
        Some(mut job) => {
            job.saved.stopped = false;
            job.save()?;
            job
        }
        None => {
            let (dest, names) = destination(archive, into_subfolder, &infos)?;
            Job::create(
                dir,
                Task::Extract {
                    archive: archive.to_path_buf(),
                    inode: meta.ino(),
                    size: meta.len(),
                    into_subfolder,
                    dest,
                    names,
                    done: BTreeSet::new(),
                },
            )?
        }
    };
    let result = extract_job(&mut job, &mut zip, &infos, password, cancelled);
    match result {
        Ok(paths) => {
            let mut entries = BTreeMap::new();
            if let Task::Extract { dest, names, .. } = job.task() {
                for info in infos.iter().filter(|i| !i.member.is_empty()) {
                    let rel = zipfile::safe_relative(&renamed(&info.member, names))?;
                    entries.insert(dest.join(rel), info.member.clone());
                }
            }
            fs::remove_file(archive).map_err(failed)?;
            job.remove();
            Ok(Extracted {
                paths,
                entries: entries.into_iter().collect(),
            })
        }
        Err(e) => {
            let untouched = matches!(job.task(), Task::Extract { done, .. } if done.is_empty());
            if untouched && e == ArchiveError::NeedPassword {
                if let Task::Extract { dest, names, .. } = job.task() {
                    created(dest, names).iter().for_each(|p| drop_empty(p));
                }
                job.remove();
            } else {
                job.saved.stopped = true;
                job.save()?;
            }
            Err(e)
        }
    }
}

fn extract_job(
    job: &mut Job,
    zip: &mut zipfile::Reader,
    infos: &[zipfile::Info],
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<Vec<PathBuf>, ArchiveError> {
    let Task::Extract {
        archive,
        dest,
        names,
        done,
        ..
    } = job.saved.task.clone()
    else {
        return Err(failed("not an extraction job"));
    };
    fs::create_dir_all(&dest).map_err(failed)?;
    let writable = OpenOptions::new()
        .write(true)
        .open(&archive)
        .map_err(failed)?;
    let mut batch: Vec<(usize, u64, u64)> = Vec::new();
    let mut bytes = 0;
    let commit = |job: &mut Job, batch: &mut Vec<(usize, u64, u64)>| -> Result<(), ArchiveError> {
        if batch.is_empty() {
            return Ok(());
        }
        fsops::sync_filesystem(&dest).map_err(failed)?;
        if let Task::Extract { done, .. } = &mut job.saved.task {
            done.extend(batch.iter().map(|b| b.0));
        }
        job.save()?;
        for (_, from, len) in batch.drain(..) {
            punch(&writable, from, len).map_err(failed)?;
        }
        Ok(())
    };
    let mut folders = Vec::new();
    let mut links = Vec::new();
    let result = (|| {
        for info in infos.iter().filter(|i| !i.member.is_empty()) {
            if cancelled() {
                return Err(ArchiveError::Cancelled);
            }
            let rel = zipfile::safe_relative(&renamed(&info.member, &names))?;
            if info.is_dir {
                let out = zipfile::make_parents(&dest, &rel)?;
                zipfile::make_folder(&out)?;
                folders.push((out, info.mode, info.modified));
                continue;
            }
            // Links keep their bytes until the end: they are made last.
            if info.is_symlink {
                links.push((rel, zipfile::link_target(zip, info, password)?));
                continue;
            }
            if done.contains(&info.index) {
                continue;
            }
            let (from, len) = {
                let raw = zip.by_index_raw(info.index).map_err(failed)?;
                let start = raw
                    .data_start()
                    .ok_or_else(|| failed("archive entry has no data"))?;
                (
                    raw.header_start(),
                    start + raw.compressed_size() - raw.header_start(),
                )
            };
            let out = zipfile::make_parents(&dest, &rel)?;
            if let Err(e) = zipfile::write_file(zip, info, &out, password, cancelled) {
                let _ = fs::remove_file(&out);
                return Err(e);
            }
            batch.push((info.index, from, len));
            bytes += len;
            if bytes >= BATCH_BYTES || batch.len() >= BATCH_ENTRIES {
                commit(job, &mut batch)?;
                bytes = 0;
            }
        }
        Ok(())
    })();
    // Whatever finished is kept, also when the run stops here.
    commit(job, &mut batch)?;
    result?;
    zipfile::make_links(&dest, links)?;
    zipfile::finish_folders(folders);
    fsops::sync_filesystem(&dest).map_err(failed)?;
    Ok(created(&dest, &names))
}

/// Every path under `item`, parents first, with its name in the zip.
fn walk(item: &Path, name: String, out: &mut Vec<(PathBuf, String)>) -> Result<(), ArchiveError> {
    let meta = fs::symlink_metadata(item).map_err(failed)?;
    out.push((item.to_path_buf(), name.clone()));
    if !meta.is_dir() {
        return Ok(());
    }
    let mut children: Vec<_> = fs::read_dir(item)
        .map_err(failed)?
        .collect::<io::Result<_>>()
        .map_err(failed)?;
    children.sort_by_key(|c| c.file_name());
    for child in children {
        let path = child.path();
        let child_name = child.file_name();
        let child_name = child_name
            .to_str()
            .ok_or_else(|| zipfile::not_unicode(&path))?;
        walk(&path, format!("{}/{}", name, child_name), out)?;
    }
    Ok(())
}

/// Keeps a copy of the central directory, which the next append overwrites.
fn save_tail(job: &Job, archive: &Path) -> Result<(), ArchiveError> {
    let file = File::open(archive).map_err(failed)?;
    file.sync_all().map_err(failed)?;
    let zip = ZipArchive::new(BufReader::new(file)).map_err(failed)?;
    let start = zip.central_directory_start();
    let mut file = File::open(archive).map_err(failed)?;
    file.seek(SeekFrom::Start(start)).map_err(failed)?;
    let mut data = start.to_le_bytes().to_vec();
    file.read_to_end(&mut data).map_err(failed)?;
    write_atomic(&job.path.with_extension("tail"), &data).map_err(failed)
}

/// Puts the zip back to its last committed state. Without a saved state
/// nothing was deleted yet, so it starts empty.
fn restore_tail(job: &Job, archive: &Path) -> Result<(), ArchiveError> {
    let Ok(data) = fs::read(job.path.with_extension("tail")) else {
        let file = File::create(archive).map_err(failed)?;
        ZipWriter::new(file).finish().map_err(failed)?;
        return save_tail(job, archive);
    };
    let (start, tail) = data
        .split_first_chunk::<8>()
        .ok_or_else(|| failed("damaged job file"))?;
    let start = u64::from_le_bytes(*start);
    let mut file = OpenOptions::new()
        .write(true)
        .open(archive)
        .map_err(failed)?;
    file.set_len(start).map_err(failed)?;
    file.seek(SeekFrom::Start(start)).map_err(failed)?;
    file.write_all(tail).map_err(failed)?;
    file.sync_all().map_err(failed)
}

/// Zips `sources` into `archive`, deleting each batch of them once it is
/// safely inside.
pub fn compress(
    dir: &Path,
    archive: &Path,
    parent: &Path,
    sources: Sources,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    // Claim the name so no other run picks it.
    let claimed = File::options()
        .write(true)
        .create_new(true)
        .open(archive)
        .and_then(|f| f.metadata())
        .map_err(failed)?;
    let job = Job::create(
        dir,
        Task::Compress {
            archive: archive.to_path_buf(),
            inode: claimed.ino(),
            parent: parent.to_path_buf(),
            items: match sources {
                Sources::Items(items) => items.to_vec(),
                Sources::Entries(_) => Vec::new(),
            },
            entries: match sources {
                Sources::Items(_) => Vec::new(),
                Sources::Entries(entries) => entries.to_vec(),
            },
            encrypted: !password.is_empty(),
        },
    )?;
    resume_compress(job, password, cancelled)
}

/// Runs a compression job from its last committed state.
pub fn resume_compress(
    job: Job,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let Task::Compress {
        archive,
        parent,
        items,
        entries,
        encrypted,
        ..
    } = job.saved.task.clone()
    else {
        return Err(failed("not a compression job"));
    };
    // Writing anywhere else could not bring back what already moved in, and
    // rolling back a different file would destroy it.
    if !job.still_matches() {
        return Err(failed(Message::key(MessageKey::ArchiveErrorNotFound)));
    }
    // Kept for later: nothing is added unencrypted by mistake.
    if encrypted && password.is_empty() {
        return Err(ArchiveError::NeedPassword);
    }
    restore_tail(&job, &archive)?;
    let sources = if entries.is_empty() {
        Sources::Items(&items)
    } else {
        Sources::Entries(&entries)
    };
    let result = compress_job(&job, &archive, &parent, sources, password, cancelled);
    // A stopped or failed run leaves a complete zip of what was committed,
    // and the rest where it was.
    if result.is_err() {
        restore_tail(&job, &archive)?;
    }
    job.remove();
    result
}

fn compress_job(
    job: &Job,
    archive: &Path,
    parent: &Path,
    sources: Sources,
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let present = |p: &Path| fs::symlink_metadata(p).is_ok();
    let mut all = Vec::new();
    match sources {
        Sources::Items(items) => {
            for item in items.iter().filter(|i| present(i)) {
                let name = item
                    .strip_prefix(parent)
                    .ok()
                    .and_then(Path::to_str)
                    .ok_or_else(|| zipfile::not_unicode(item))?;
                walk(item, name.to_string(), &mut all)?;
            }
        }
        Sources::Entries(entries) => {
            all.extend(entries.iter().filter(|e| present(&e.0)).cloned());
        }
    }
    let mut rest = all.iter().peekable();
    while rest.peek().is_some() {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .open(archive)
            .map_err(failed)?;
        let mut old = zipfile::open(archive)?;
        let present: BTreeMap<String, zipfile::Info> = zipfile::infos(&mut old)?
            .into_iter()
            .map(|i| (i.member.clone(), i))
            .collect();
        let mut zip = ZipWriter::new_append(file).map_err(failed)?;
        let mut batch = Vec::new();
        let mut added = Vec::new();
        let mut bytes = 0;
        while bytes < BATCH_BYTES && batch.len() < BATCH_ENTRIES {
            let Some((path, name)) = rest.next() else {
                break;
            };
            if cancelled() {
                return Err(ArchiveError::Cancelled);
            }
            let meta = fs::symlink_metadata(path).map_err(failed)?;
            if !(meta.is_file() || meta.is_dir() || meta.is_symlink()) {
                continue;
            }
            match present.get(name) {
                // Added just before an interruption. A file that changed
                // since then stays where it is.
                Some(info) if !meta.is_dir() && !same_content(&mut old, info, path, password)? => {
                    continue
                }
                Some(_) => {}
                None => {
                    zipfile::add_one(&mut zip, path, name, password, cancelled)?;
                    added.push(name.clone());
                }
            }
            bytes += meta.len();
            batch.push((path.clone(), meta));
        }
        zip.finish().map_err(failed)?;
        verify(archive, &added, password, cancelled)?;
        save_tail(job, archive)?;
        for (path, before) in batch.iter().filter(|b| !b.1.is_dir()) {
            let unchanged = fs::symlink_metadata(path)
                .is_ok_and(|now| now.len() == before.len() && now.mtime() == before.mtime());
            if unchanged {
                fs::remove_file(path).map_err(failed)?;
            }
        }
    }
    // Only folders that ended up empty go, also ones the zip never listed.
    let mut folders = BTreeSet::new();
    for (path, _) in &all {
        folders.extend(
            path.ancestors()
                .take_while(|p| *p != parent && p.starts_with(parent)),
        );
    }
    for folder in folders.into_iter().rev() {
        if fs::symlink_metadata(folder).is_ok_and(|m| m.is_dir()) {
            let _ = fs::remove_dir(folder);
        }
    }
    Ok(())
}

/// Whether `path` still holds what the zip has for it.
fn same_content(
    zip: &mut zipfile::Reader,
    info: &zipfile::Info,
    path: &Path,
    password: &str,
) -> Result<bool, ArchiveError> {
    let meta = fs::symlink_metadata(path).map_err(failed)?;
    if meta.is_symlink() {
        let to = fs::read_link(path).map_err(failed)?;
        return Ok(info.is_symlink
            && to.to_str() == Some(zipfile::link_target(zip, info, password)?.as_str()));
    }
    if info.is_symlink || info.size != meta.len() {
        return Ok(false);
    }
    let mut entry = zipfile::entry(zip, info, password)?;
    let mut file = File::open(path).map_err(failed)?;
    let (mut packed, mut disk) = (vec![0; 1 << 16], vec![0; 1 << 16]);
    loop {
        let n = entry.read(&mut packed).map_err(failed)?;
        if n == 0 {
            return Ok(true);
        }
        if file.read_exact(&mut disk[..n]).is_err() || packed[..n] != disk[..n] {
            return Ok(false);
        }
    }
}

/// Reads the new entries back, which checks their CRC.
fn verify(
    archive: &Path,
    names: &[String],
    password: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<(), ArchiveError> {
    let added: BTreeSet<&str> = names.iter().map(String::as_str).collect();
    let mut zip = zipfile::open(archive)?;
    for info in zipfile::infos(&mut zip)? {
        if info.is_dir || !added.contains(info.member.as_str()) {
            continue;
        }
        let mut entry = zipfile::entry(&mut zip, &info, password)?;
        zipfile::copy(&mut entry, &mut io::sink(), cancelled)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sandbox(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-inplace-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("src")).unwrap();
        d
    }

    /// The cut-off jobs, once their locks are free: a program another test
    /// is starting shares a lock until it has started.
    fn cut_off(jobs: &Path) -> Vec<Job> {
        for _ in 0..200 {
            let found = interrupted(jobs);
            if !found.is_empty() {
                return found;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        Vec::new()
    }

    /// Files too random to shrink, so freed space is measurable.
    fn fill(folder: &Path, count: u32) {
        fs::create_dir_all(folder).unwrap();
        let mut x = 0x9E37_79B9u32;
        for n in 0..count {
            let data: Vec<u8> = (0..300_000)
                .map(|_| {
                    x ^= x << 13;
                    x ^= x >> 17;
                    x ^= x << 5;
                    x as u8
                })
                .collect();
            fs::write(folder.join(format!("f{n:04}")), data).unwrap();
        }
    }

    #[test]
    fn extraction_stops_and_continues_while_freeing_the_archive() {
        let d = sandbox("extract");
        fill(&d.join("src/demo"), 6);
        let arch = d.join("a.zip");
        zipfile::compress(&arch, &d.join("src"), &[d.join("src/demo")], "", &|| false).unwrap();
        if !can_extract(&arch) {
            return;
        }
        let jobs = d.join("jobs");
        let before = fs::metadata(&arch).unwrap().blocks();
        let third = d.join("demo/f0002");
        assert_eq!(
            extract(&jobs, &arch, false, "", &|| third.exists()),
            Err(ArchiveError::Cancelled)
        );
        assert!(fs::metadata(&arch).unwrap().blocks() < before);
        assert!(interrupted(&jobs).is_empty(), "cancelled jobs stay put");

        // The next run has to find the job, so wait for its lock (see cut_off).
        for _ in 0..200 {
            if !all_jobs(&jobs).is_empty() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let paths = extract(&jobs, &arch, false, "", &|| false).unwrap();
        assert_eq!(paths.paths, [d.join("demo")]);
        assert!(!arch.exists());
        for n in 0..6 {
            let name = format!("demo/f{n:04}");
            assert_eq!(
                fs::read(d.join(&name)).unwrap(),
                fs::read(d.join("src").join(&name)).unwrap()
            );
        }
        assert!(all_jobs(&jobs).is_empty());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn compression_moves_sources_in_and_survives_a_stop() {
        let d = sandbox("compress");
        let src = d.join("src/demo");
        fill(&src, BATCH_ENTRIES as u32 + 20);
        let arch = d.join("m.zip");
        let jobs = d.join("jobs");
        // Stops once the first batch has moved in.
        let gone = src.join("f0000");
        let first = compress(
            &jobs,
            &arch,
            &d.join("src"),
            Sources::Items(std::slice::from_ref(&src)),
            "",
            &|| !gone.exists(),
        );
        assert_eq!(first, Err(ArchiveError::Cancelled));
        let inside = zipfile::list(&arch).unwrap().len();
        let left = fs::read_dir(&src).unwrap().count();
        assert!(inside > 1 && left > 0);
        assert_eq!(inside - 1 + left, BATCH_ENTRIES + 20, "nothing lost");
        assert!(all_jobs(&jobs).is_empty());

        let rest = d.join("r.zip");
        compress(
            &jobs,
            &rest,
            &d.join("src"),
            Sources::Items(std::slice::from_ref(&src)),
            "",
            &|| false,
        )
        .unwrap();
        assert!(!src.exists());
        assert_eq!(zipfile::list(&rest).unwrap().len(), left + 1);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_cut_off_append_is_rolled_back() {
        let d = sandbox("crash");
        let src = d.join("src/demo");
        fill(&src, 3);
        let arch = d.join("c.zip");
        let jobs = d.join("jobs");
        let inode = File::create(&arch).unwrap().metadata().unwrap().ino();
        let job = Job::create(
            &jobs,
            Task::Compress {
                archive: arch.clone(),
                inode,
                parent: d.join("src"),
                items: vec![src.clone()],
                entries: Vec::new(),
                encrypted: false,
            },
        )
        .unwrap();
        restore_tail(&job, &arch).unwrap();
        // Half an append: the central directory is gone.
        fs::write(&arch, b"PK\x03\x04 half written").unwrap();
        drop(job);
        let mut left = cut_off(&jobs);
        assert_eq!(left.len(), 1);
        resume_compress(left.remove(0), "", &|| false).unwrap();
        assert_eq!(zipfile::list(&arch).unwrap().len(), 4);
        assert!(!src.exists());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_resumed_compress_keeps_a_file_changed_since_it_was_added() {
        let d = sandbox("changed");
        let src = d.join("src/demo");
        fill(&src, 3);
        let arch = d.join("c.zip");
        let jobs = d.join("jobs");
        zipfile::compress(
            &arch,
            &d.join("src"),
            std::slice::from_ref(&src),
            "",
            &|| false,
        )
        .unwrap();
        let inode = fs::metadata(&arch).unwrap().ino();
        // Same size, different bytes.
        fs::write(src.join("f0001"), vec![7u8; 300_000]).unwrap();
        let job = Job::create(
            &jobs,
            Task::Compress {
                archive: arch.clone(),
                inode,
                parent: d.join("src"),
                items: vec![src.clone()],
                entries: Vec::new(),
                encrypted: false,
            },
        )
        .unwrap();
        // Cut off after the batch was committed, before its files went.
        save_tail(&job, &arch).unwrap();
        drop(job);
        resume_compress(cut_off(&jobs).remove(0), "", &|| false).unwrap();
        assert!(src.join("f0001").exists(), "the newer file stays");
        assert!(!src.join("f0000").exists());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_link_leading_out_is_noticed_before_anything_is_removed() {
        let d = sandbox("links");
        let src = d.join("src/demo");
        fs::create_dir_all(&src).unwrap();
        fs::write(src.join("a"), b"a").unwrap();
        std::os::unix::fs::symlink("a", src.join("near")).unwrap();
        let items = std::slice::from_ref(&src);
        let arch = d.join("in.zip");
        zipfile::compress(&arch, &d.join("src"), items, "", &|| false).unwrap();
        assert!(!links_leave(&d.join("src"), items));
        assert!(!zipfile::loses_links(&arch));

        std::os::unix::fs::symlink("/etc/hostname", src.join("far")).unwrap();
        let arch = d.join("out.zip");
        zipfile::compress(&arch, &d.join("src"), items, "", &|| false).unwrap();
        assert!(links_leave(&d.join("src"), items));
        assert!(zipfile::loses_links(&arch));
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn an_extraction_packs_back_under_the_old_names() {
        let d = sandbox("repack");
        fill(&d.join("src/demo/inner"), 2);
        let arch = d.join("a.zip");
        zipfile::compress(&arch, &d.join("src"), &[d.join("src/demo")], "pw", &|| {
            false
        })
        .unwrap();
        if !can_extract(&arch) {
            return;
        }
        // The name is taken, so the folder comes out renamed.
        fs::create_dir(d.join("demo")).unwrap();
        let jobs = d.join("jobs");
        let out = extract(&jobs, &arch, false, "pw", &|| false).unwrap();
        assert_eq!(out.paths, [d.join("demo (2)")]);
        fs::write(d.join("demo (2)/added later"), b"mine").unwrap();
        compress(
            &jobs,
            &arch,
            &d,
            Sources::Entries(&out.entries),
            "pw",
            &|| false,
        )
        .unwrap();
        let names: Vec<String> = zipfile::list(&arch)
            .unwrap()
            .into_iter()
            .map(|e| e.path)
            .collect();
        assert!(names.iter().all(|n| n.starts_with("demo")), "{names:?}");
        assert!(names.iter().any(|n| n == "demo/inner/f0001"));
        assert!(!d.join("demo (2)/inner").exists());
        assert!(d.join("demo (2)/added later").exists());
        fs::remove_dir_all(&d).unwrap();
    }
}
