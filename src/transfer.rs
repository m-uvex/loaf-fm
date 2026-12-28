//! Copy and move with a journal on disk, so a run cut off by a crash or
//! shutdown carries on where it left off.
//!
//! Every file is written beside its final name and renamed into place once it
//! is whole, so a file that exists is complete and is never written over. A
//! moved source is deleted only after its copy is on disk.

use crate::fsops::{self, Monitor};
use crate::inplace::{Job, Task};
use crate::message::{Message, MessageKey};
use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

#[derive(serde::Serialize, serde::Deserialize, Clone, Debug)]
pub struct Item {
    pub from: PathBuf,
    pub to: PathBuf,
    /// `to` already existed and is being replaced.
    pub overwrite: bool,
    /// Where an overwriting item is built before it takes the old one's place.
    stage: Option<PathBuf>,
    /// The whole copy is on disk; only deleting the source is left.
    copied: bool,
    pub done: bool,
    /// The replaced item, set aside so a reset can put it back.
    #[serde(default)]
    pub old: Option<PathBuf>,
}

impl Item {
    pub fn new(from: PathBuf, to: PathBuf, overwrite: bool) -> Item {
        Item {
            from,
            to,
            overwrite,
            stage: None,
            copied: false,
            done: false,
            old: None,
        }
    }
}

/// A journalled run. `errors` pairs the source that failed with why.
pub struct Run {
    pub items: Vec<Item>,
    pub errors: Vec<(PathBuf, io::Error)>,
}

fn cancelled() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "cancelled")
}

fn exists(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok()
}

fn job_error(e: impl std::fmt::Display) -> io::Error {
    io::Error::other(e.to_string())
}

/// Deletes the items that overwrites set aside.
pub fn drop_replaced(items: &mut [Item]) {
    for item in items {
        if let Some(old) = item.old.take() {
            fsops::drop_old(&item.to, &old);
        }
    }
}

/// Called after each finished item, to drop what was set aside when the room
/// it takes is needed.
pub type Settle<'a> = &'a mut dyn FnMut(&mut [Item]);

/// Starts a journalled copy or move. `dir` is where job files live.
pub fn start(
    dir: &Path,
    moving: bool,
    dest: &Path,
    mut items: Vec<Item>,
    mon: &dyn Monitor,
    settle: Settle,
) -> io::Result<Run> {
    // The names were picked as free; anything there now is not ours to fill.
    if items.iter().any(|i| !i.overwrite && exists(&i.to)) {
        return Err(io::ErrorKind::AlreadyExists.into());
    }
    let stamp = std::time::UNIX_EPOCH.elapsed().map_or(0, |d| d.as_nanos());
    for (n, item) in items.iter_mut().enumerate().filter(|(_, i)| i.overwrite) {
        item.stage = Some(item.to.with_file_name(format!(".loaf-new-{stamp}-{n}")));
    }
    let job = Job::create(
        dir,
        Task::Transfer {
            moving,
            dest: dest.to_path_buf(),
            items,
        },
    )
    .map_err(job_error)?;
    run(job, mon, settle, true)
}

/// Runs a job from wherever it got to. The job is removed afterwards, whether
/// it finished, failed or was cancelled: only a crash leaves one behind.
pub fn resume(job: Job, mon: &dyn Monitor, settle: Settle) -> io::Result<Run> {
    run(job, mon, settle, false)
}

/// `fresh` is false after a cut off run, when targets may hold our own work.
fn run(mut job: Job, mon: &dyn Monitor, settle: Settle, fresh: bool) -> io::Result<Run> {
    let Task::Transfer {
        moving,
        dest,
        mut items,
    } = job.task().clone()
    else {
        return Err(job_error("not a transfer job"));
    };
    let part = dest.join(format!(".loaf-part-{}", job.id()));
    let mut errors = Vec::new();
    for n in 0..items.len() {
        if items[n].done {
            let (bytes, _) = fsops::measure(std::slice::from_ref(&items[n].to), &fsops::Silent);
            mon.advance(bytes, &items[n].to);
            continue;
        }
        if mon.cancelled() {
            break;
        }
        let made = items[n].stage.as_ref().unwrap_or(&items[n].to).clone();
        let existed = exists(&made);
        // On a new run, anything already at the target is someone else's, and
        // a missing source was not moved by us.
        let result = if fresh && existed {
            Err(io::ErrorKind::AlreadyExists.into())
        } else if fresh && !exists(&items[n].from) {
            Err(io::ErrorKind::NotFound.into())
        } else {
            one(&mut job, &mut items, n, moving, &part, mon)
        };
        match result {
            Ok(old) => {
                items[n].done = true;
                items[n].old = old;
                // Recorded only once the data is safe: a done item is never
                // looked at again.
                if moving || items[n].overwrite {
                    record(&mut job, &items)?;
                }
                settle(&mut items);
            }
            Err(e) => {
                let item = &items[n];
                let taken = e.kind() == io::ErrorKind::AlreadyExists;
                give_up(item, item.stage.is_some() || !(existed || taken));
                let _ = fs::remove_file(&part);
                if e.kind() == io::ErrorKind::Interrupted {
                    break;
                }
                errors.push((item.from.clone(), e));
            }
        }
    }
    job.remove();
    Ok(Run { items, errors })
}

/// Cleans up after an item that failed or was cancelled, never removing the
/// only copy of anything.
fn give_up(item: &Item, ours: bool) {
    let made = item.stage.as_ref().unwrap_or(&item.to);
    if !item.copied && exists(&item.from) {
        // The source is still whole: take back what was half made.
        if ours {
            let _ = fsops::remove_tree(made);
        }
        return;
    }
    // An overwrite that stopped with the data staged under a hidden name.
    if item.stage.is_some() && exists(made) {
        let back = !exists(&item.from) && fsops::rename_noreplace(made, &item.from).is_ok();
        if !back {
            if let Ok(Some(old)) = swap(made, &item.to) {
                fsops::drop_old(&item.to, &old);
            }
        }
    }
}

fn record(job: &mut Job, items: &[Item]) -> io::Result<()> {
    job.set_items(items).map_err(job_error)
}

fn one(
    job: &mut Job,
    items: &mut [Item],
    n: usize,
    moving: bool,
    part: &Path,
    mon: &dyn Monitor,
) -> io::Result<Option<PathBuf>> {
    let item = items[n].clone();
    let out = item.stage.clone().unwrap_or_else(|| item.to.clone());
    if fsops::is_inside(&out, &item.from) {
        return Err(job_error(Message::key(MessageKey::FsopsErrorCopyIntoSelf)));
    }
    // Replacing a folder with something inside it would delete the rest.
    if item.stage.is_some() && item.from != item.to && fsops::is_inside(&item.from, &item.to) {
        return Err(job_error(Message::key(MessageKey::FsopsErrorOverlap)));
    }
    if moving && !exists(&item.from) {
        // Everything left the source before the run was cut off.
        if item.stage.is_some() && exists(&out) {
            return swap(&out, &item.to);
        }
        return if exists(&item.to) {
            Ok(item.stage.as_deref().map(set_aside).filter(|o| exists(o)))
        } else {
            Err(io::ErrorKind::NotFound.into())
        };
    }
    if !item.copied {
        // A rename needs no copy, when both sides are on one drive.
        if moving {
            match fsops::rename_noreplace(&item.from, &out) {
                Ok(()) => {
                    let (bytes, _) = fsops::measure(std::slice::from_ref(&out), &fsops::Silent);
                    mon.advance(bytes, &item.from);
                    return finish(&item, &out);
                }
                Err(e) if e.raw_os_error() == Some(libc::EXDEV) => {}
                Err(e) => return Err(e),
            }
        }
        merge(&item.from, &out, part, mon)?;
    }
    if moving {
        fsops::sync_filesystem(&out)?;
        items[n].copied = true;
        record(job, items)?;
        fsops::remove_tree(&item.from)?;
    } else if item.stage.is_some() {
        fsops::sync_filesystem(&out)?;
    }
    finish(&item, &out)
}

fn finish(item: &Item, out: &Path) -> io::Result<Option<PathBuf>> {
    match item.stage {
        Some(_) => swap(out, &item.to),
        None => Ok(None),
    }
}

fn set_aside(staged: &Path) -> PathBuf {
    staged.with_extension("old")
}

/// Puts `staged` in place of `target`. Returns where the old item now is.
fn swap(staged: &Path, target: &Path) -> io::Result<Option<PathBuf>> {
    let old = set_aside(staged);
    if exists(target) {
        if exists(&old) {
            // A cut off run got this far: the old item is already aside.
            fsops::remove_tree(target)?;
        } else {
            fsops::rename_noreplace(target, &old)?;
        }
    }
    if let Err(e) = fsops::rename_noreplace(staged, target) {
        let _ = fsops::rename_noreplace(&old, target);
        return Err(e);
    }
    Ok(Some(old).filter(|o| exists(o)))
}

/// Whether `out` already holds `src`: same size and time (FAT keeps times to
/// two seconds).
fn same_file(src: &fs::Metadata, out: &fs::Metadata) -> bool {
    src.len() == out.len() && (src.mtime() - out.mtime()).abs() <= 2
}

/// Copies what `out` is still missing from `src`. Nothing in `out` is ever
/// written over: a different file under the same name gets a numbered copy.
fn merge(src: &Path, out: &Path, part: &Path, mon: &dyn Monitor) -> io::Result<()> {
    mon.wait_if_paused();
    if mon.cancelled() {
        return Err(cancelled());
    }
    let meta = fs::symlink_metadata(src)?;
    let kind = meta.file_type();
    let there = fs::symlink_metadata(out).ok();
    if kind.is_dir() {
        let out = match &there {
            Some(m) if m.is_dir() => out.to_path_buf(),
            _ => {
                let new = free(out);
                fs::create_dir(&new)?;
                new
            }
        };
        fsops::keep_writable(&out)?;
        for entry in fs::read_dir(src)? {
            let entry = entry?;
            merge(&entry.path(), &out.join(entry.file_name()), part, mon)?;
        }
        fsops::copy_folder_meta(&meta, &out)?;
        mon.advance(0, src);
    } else if kind.is_symlink() {
        let link = fs::read_link(src)?;
        if fs::read_link(out).ok().as_deref() != Some(link.as_path()) {
            fsops::copy_tree(src, &free(out), mon)?;
        }
    } else if kind.is_file() {
        if there
            .as_ref()
            .is_some_and(|m| m.is_file() && same_file(&meta, m))
        {
            mon.advance(meta.len(), src);
            return Ok(());
        }
        let _ = fs::remove_file(part);
        // In the destination folder, unless the file lands on another drive
        // mounted below it.
        let part = match out.parent().filter(|p| !same_drive(p, part)) {
            Some(parent) => parent.join(part.file_name().unwrap_or_default()),
            None => part.to_path_buf(),
        };
        let _ = fs::remove_file(&part);
        fsops::copy_tree(src, &part, mon)?;
        fsops::rename_noreplace(&part, &free(out))?;
    }
    Ok(())
}

fn same_drive(folder: &Path, part: &Path) -> bool {
    let dev = |p: &Path| fs::metadata(p).map(|m| m.dev()).ok();
    part.parent().and_then(dev) == dev(folder)
}

fn free(out: &Path) -> PathBuf {
    if !exists(out) {
        return out.to_path_buf();
    }
    let parent = out.parent().unwrap_or(Path::new("/"));
    let name = out.file_name().unwrap_or_default().to_string_lossy();
    fsops::unique_name(parent, &name)
}

/// Moves one item across drives or within one, journalled. For undo and redo.
pub fn move_one(dir: &Path, from: &Path, to: &Path, mon: &dyn Monitor) -> io::Result<()> {
    if exists(to) {
        return Err(io::ErrorKind::AlreadyExists.into());
    }
    if mon.cancelled() {
        return Err(cancelled());
    }
    let dest = to.parent().unwrap_or(Path::new("/"));
    let item = Item::new(from.to_path_buf(), to.to_path_buf(), false);
    let mut run = start(dir, true, dest, vec![item], mon, &mut |_| {})?;
    match run.errors.pop() {
        Some((_, e)) => Err(e),
        None if run.items[0].done => Ok(()),
        None => Err(cancelled()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fsops::Silent;

    fn sandbox(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-transfer-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("src/sub")).unwrap();
        fs::create_dir_all(d.join("dest")).unwrap();
        fs::write(d.join("src/a"), b"first").unwrap();
        fs::write(d.join("src/sub/b"), b"second").unwrap();
        d
    }

    /// Stops after `left` checks, like a cancel part way in.
    struct After(std::sync::atomic::AtomicUsize);
    impl Monitor for After {
        // `try_update` replaces this from Rust 1.99, newer than some builders.
        #[allow(deprecated)]
        fn cancelled(&self) -> bool {
            use std::sync::atomic::Ordering::Relaxed;
            self.0
                .fetch_update(Relaxed, Relaxed, |n| n.checked_sub(1))
                .is_err()
        }
        fn advance(&self, _: u64, _: &Path) {}
    }

    #[test]
    fn a_cut_off_copy_carries_on_without_overwriting() {
        let d = sandbox("copy");
        let jobs = d.join("jobs");
        let out = d.join("dest/src");
        // What a crash leaves: one file whole, one changed by someone else.
        fs::create_dir_all(out.join("sub")).unwrap();
        fsops::copy_tree(&d.join("src/a"), &out.join("a"), &Silent).unwrap();
        fs::write(out.join("sub/b"), b"not ours, longer").unwrap();
        let job = Job::create(
            &jobs,
            Task::Transfer {
                moving: false,
                dest: d.join("dest"),
                items: vec![Item::new(d.join("src"), out.clone(), false)],
            },
        )
        .unwrap();
        let run = resume(job, &Silent, &mut |_| {}).unwrap();
        assert!(run.errors.is_empty() && run.items[0].done);
        assert_eq!(fs::read(out.join("a")).unwrap(), b"first");
        assert_eq!(fs::read(out.join("sub/b")).unwrap(), b"not ours, longer");
        assert_eq!(fs::read(out.join("sub/b (2)")).unwrap(), b"second");
        assert_eq!(fs::read_dir(&out).unwrap().count(), 2);
        assert!(crate::inplace::interrupted(&jobs).is_empty());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_move_to_another_drive_keeps_the_source_until_it_is_across() {
        let d = sandbox("cross");
        let other = PathBuf::from(format!("/dev/shm/loaf-transfer-{}", std::process::id()));
        let dev = |p: &Path| fs::metadata(p).map(|m| m.dev()).ok();
        if fs::create_dir_all(&other).is_err() || dev(&other) == dev(&d) {
            return;
        }
        let jobs = d.join("jobs");
        let item = || Item::new(d.join("src"), other.join("src"), false);
        let stopped = start(
            &jobs,
            true,
            &other,
            vec![item()],
            &After(3.into()),
            &mut drop_replaced,
        )
        .unwrap();
        assert!(!stopped.items[0].done);
        assert!(d.join("src/a").exists() && d.join("src/sub/b").exists());
        assert_eq!(
            fs::read_dir(&other).unwrap().count(),
            0,
            "nothing half made"
        );

        let run = start(
            &jobs,
            true,
            &other,
            vec![item()],
            &Silent,
            &mut drop_replaced,
        )
        .unwrap();
        assert!(run.errors.is_empty() && run.items[0].done);
        assert!(!d.join("src").exists());
        assert_eq!(fs::read(other.join("src/sub/b")).unwrap(), b"second");
        assert_eq!(fs::read_dir(&other).unwrap().count(), 1);
        fs::remove_dir_all(&other).unwrap();
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_taken_target_or_an_enclosing_one_is_never_deleted() {
        let d = sandbox("clash");
        let jobs = d.join("jobs");
        fs::create_dir_all(d.join("two")).unwrap();
        fs::write(d.join("two/a"), b"other").unwrap();
        let item = |from: &str| Item::new(d.join(from), d.join("dest/a"), false);
        let run = start(
            &jobs,
            true,
            &d.join("dest"),
            vec![item("src/a"), item("two/a")],
            &Silent,
            &mut drop_replaced,
        )
        .unwrap();
        assert_eq!(run.errors.len(), 1);
        assert_eq!(fs::read(d.join("dest/a")).unwrap(), b"first");
        assert_eq!(fs::read(d.join("two/a")).unwrap(), b"other");

        fs::create_dir_all(d.join("dest/p/p")).unwrap();
        fs::write(d.join("dest/p/keep"), b"keep").unwrap();
        let run = start(
            &jobs,
            true,
            &d.join("dest"),
            vec![Item::new(d.join("dest/p/p"), d.join("dest/p"), true)],
            &Silent,
            &mut drop_replaced,
        )
        .unwrap();
        assert_eq!(run.errors.len(), 1);
        assert!(d.join("dest/p/keep").exists() && d.join("dest/p/p").exists());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn move_overwrite_and_cancel() {
        let d = sandbox("move");
        let jobs = d.join("jobs");
        fs::write(d.join("dest/a"), b"old").unwrap();
        let item = || Item::new(d.join("src/a"), d.join("dest/a"), true);
        let stopped = start(
            &jobs,
            true,
            &d.join("dest"),
            vec![item()],
            &After(0.into()),
            &mut drop_replaced,
        )
        .unwrap();
        assert!(!stopped.items[0].done);
        assert_eq!(fs::read(d.join("dest/a")).unwrap(), b"old");
        let run = start(
            &jobs,
            true,
            &d.join("dest"),
            vec![item()],
            &Silent,
            &mut drop_replaced,
        )
        .unwrap();
        assert!(run.errors.is_empty());
        assert_eq!(fs::read(d.join("dest/a")).unwrap(), b"first");
        assert!(!d.join("src/a").exists());
        assert_eq!(fs::read_dir(d.join("dest")).unwrap().count(), 1);
        move_one(&jobs, &d.join("dest/a"), &d.join("src/a"), &Silent).unwrap();
        assert!(d.join("src/a").exists());
        fs::remove_dir_all(&d).unwrap();
    }
}
