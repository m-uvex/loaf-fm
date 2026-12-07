//! Native file transfer engine: copy / move / delete with progress, cancel,
//! metadata preservation and a filesystem flush once the data is written.
//!
//! Nothing in here touches Qt so it can run on worker threads and be unit
//! tested on its own.

use crate::message::{Message, MessageKey};
use std::ffi::CString;
use std::fs;
use std::io::{self, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Hooks a transfer reports through. `cancelled` is polled between chunks.
pub trait Monitor {
    fn cancelled(&self) -> bool;
    /// Checkpoint hook: block here while the operation is paused. The default
    /// never pauses, so monitors that do not support pausing are unchanged.
    fn wait_if_paused(&self) {}
    /// `bytes` were written while working on `current`.
    fn advance(&self, bytes: u64, current: &Path);
}

/// A monitor that never cancels and ignores progress (tests, small jobs).
pub struct Silent;
impl Monitor for Silent {
    fn cancelled(&self) -> bool {
        false
    }
    fn advance(&self, _bytes: u64, _current: &Path) {}
}

fn cancelled_err() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "cancelled")
}

/// Sleep in short steps while `is_paused()` holds, but return as soon as the
/// monitor is cancelled. Cancellation wins over pause: the worker unwinds and
/// removes any partial destination without waiting for a resume.
pub fn wait_while_paused(mon: &dyn Monitor, is_paused: impl Fn() -> bool) {
    while is_paused() && !mon.cancelled() {
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Detailed recursive measurement result (symlinks are not followed).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct MeasureResult {
    pub bytes: u64,
    pub count: u64,
    pub had_errors: bool,
}

/// Total bytes and entry count below `paths` (symlinks are not followed),
/// reporting whether any metadata or directory-read errors occurred.
pub fn measure_detailed(paths: &[PathBuf], mon: &dyn Monitor) -> MeasureResult {
    let mut res = MeasureResult::default();
    let mut stack: Vec<PathBuf> = paths.to_vec();
    while let Some(p) = stack.pop() {
        mon.wait_if_paused();
        if mon.cancelled() {
            break;
        }
        let meta = match fs::symlink_metadata(&p) {
            Ok(m) => m,
            Err(_) => {
                res.had_errors = true;
                continue;
            }
        };
        res.count = res.count.saturating_add(1);
        if meta.is_dir() {
            match fs::read_dir(&p) {
                Ok(rd) => {
                    for entry in rd {
                        if mon.cancelled() {
                            break;
                        }
                        match entry {
                            Ok(e) => stack.push(e.path()),
                            Err(_) => res.had_errors = true,
                        }
                    }
                }
                Err(_) => res.had_errors = true,
            }
        } else if meta.is_file() {
            res.bytes = res.bytes.saturating_add(meta.len());
        }
    }
    res
}

/// Total bytes and entry count below `paths` (symlinks are not followed).
pub fn measure(paths: &[PathBuf], mon: &dyn Monitor) -> (u64, u64) {
    let res = measure_detailed(paths, mon);
    (res.bytes, res.count)
}

/// True when `inner` is `outer` or lives below it (lexically, after resolving
/// the parents so `a/../b` style inputs can't sneak past).
pub fn is_inside(inner: &Path, outer: &Path) -> bool {
    let canon = |p: &Path| -> PathBuf {
        match (p.parent(), p.file_name()) {
            (Some(parent), Some(name)) => fs::canonicalize(parent)
                .map(|c| c.join(name))
                .unwrap_or_else(|_| p.to_path_buf()),
            _ => p.to_path_buf(),
        }
    };
    canon(inner).starts_with(canon(outer))
}

fn set_times(fd: i32, meta: &fs::Metadata) {
    let times = [
        libc::timespec {
            tv_sec: meta.atime() as libc::time_t,
            tv_nsec: meta.atime_nsec() as _,
        },
        libc::timespec {
            tv_sec: meta.mtime() as libc::time_t,
            tv_nsec: meta.mtime_nsec() as _,
        },
    ];
    unsafe {
        libc::futimens(fd, times.as_ptr());
    }
}

fn set_path_times(path: &Path, meta: &fs::Metadata) {
    let Ok(c) = CString::new(path.as_os_str().as_bytes()) else {
        return;
    };
    let times = [
        libc::timespec {
            tv_sec: meta.atime() as libc::time_t,
            tv_nsec: meta.atime_nsec() as _,
        },
        libc::timespec {
            tv_sec: meta.mtime() as libc::time_t,
            tv_nsec: meta.mtime_nsec() as _,
        },
    ];
    unsafe {
        libc::utimensat(
            libc::AT_FDCWD,
            c.as_ptr(),
            times.as_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        );
    }
}

const CHUNK: usize = 8 * 1024 * 1024;

/// Copies the contents of `src` into `dst`, using `copy_file_range` (which
/// lets the kernel/filesystem do server-side or reflink copies) and falling
/// back to a plain read/write loop when the kernel refuses.
fn copy_data(
    src: &mut fs::File,
    dst: &mut fs::File,
    path: &Path,
    mon: &dyn Monitor,
) -> io::Result<()> {
    let mut use_range = true;
    let mut buf: Vec<u8> = Vec::new();
    loop {
        mon.wait_if_paused();
        if mon.cancelled() {
            return Err(cancelled_err());
        }
        if use_range {
            let n = unsafe {
                libc::copy_file_range(
                    src.as_raw_fd(),
                    std::ptr::null_mut(),
                    dst.as_raw_fd(),
                    std::ptr::null_mut(),
                    CHUNK,
                    0,
                )
            };
            if n > 0 {
                mon.advance(n as u64, path);
                continue;
            }
            if n == 0 {
                return Ok(());
            }
            let err = io::Error::last_os_error();
            match err.raw_os_error() {
                Some(libc::EXDEV)
                | Some(libc::ENOSYS)
                | Some(libc::EINVAL)
                | Some(libc::EOPNOTSUPP)
                | Some(libc::EPERM) => {
                    use_range = false;
                    buf.resize(1024 * 1024, 0);
                }
                Some(libc::EINTR) => continue,
                _ => return Err(err),
            }
        } else {
            let n = match src.read(&mut buf) {
                Ok(0) => return Ok(()),
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(e),
            };
            dst.write_all(&buf[..n])?;
            mon.advance(n as u64, path);
        }
    }
}

/// Best-effort permission preservation: non-POSIX filesystems (CIFS/SMB
/// mounted with `nounix`, exFAT, FAT32, NTFS) return EOPNOTSUPP/EPERM/ENOSYS
/// when setting POSIX mode bits on a newly created file or directory.
fn ignore_unsupported_perm(res: io::Result<()>) -> io::Result<()> {
    match res {
        Ok(()) => Ok(()),
        Err(e)
            if matches!(
                e.raw_os_error(),
                Some(libc::EOPNOTSUPP)
                    | Some(libc::ENOSYS)
                    | Some(libc::EINVAL)
                    | Some(libc::EPERM)
            ) =>
        {
            Ok(())
        }
        Err(e) => Err(e),
    }
}

fn copy_file(src: &Path, dst: &Path, meta: &fs::Metadata, mon: &dyn Monitor) -> io::Result<()> {
    let mut input = fs::File::open(src)?;
    // create_new: never clobber something that appeared in the meantime.
    let mut output = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(dst)?;
    let result = copy_data(&mut input, &mut output, src, mon).and_then(|_| {
        ignore_unsupported_perm(
            output.set_permissions(fs::Permissions::from_mode(meta.mode() & 0o7777)),
        )?;
        set_times(output.as_raw_fd(), meta);
        Ok(())
    });
    if result.is_err() {
        drop(output);
        let _ = fs::remove_file(dst);
    }
    result
}

/// Recursively copies `src` to `dst` (which must not exist). Symlinks are
/// copied as links, permissions and timestamps are kept. Special files
/// (sockets, fifos, devices) are skipped.
pub fn copy_tree(src: &Path, dst: &Path, mon: &dyn Monitor) -> io::Result<()> {
    if is_inside(dst, src) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            Message::key(MessageKey::FsopsErrorCopyIntoSelf).to_string(),
        ));
    }
    let result = copy_tree_inner(src, dst, mon);
    if result.is_err() {
        // Leave no half-copied item behind; the source is untouched.
        let _ = remove_tree(dst);
    }
    result
}

fn copy_tree_inner(src: &Path, dst: &Path, mon: &dyn Monitor) -> io::Result<()> {
    mon.wait_if_paused();
    if mon.cancelled() {
        return Err(cancelled_err());
    }
    let meta = fs::symlink_metadata(src)?;
    let ft = meta.file_type();
    if ft.is_symlink() {
        let target = fs::read_link(src)?;
        std::os::unix::fs::symlink(&target, dst)?;
        set_path_times(dst, &meta);
        mon.advance(0, src);
    } else if ft.is_dir() {
        fs::create_dir(dst)?;
        // Keep the folder writable while filling it, apply the real mode after.
        let _ = fs::set_permissions(dst, fs::Permissions::from_mode(0o700));
        for entry in fs::read_dir(src)? {
            let entry = entry?;
            copy_tree_inner(&entry.path(), &dst.join(entry.file_name()), mon)?;
        }
        ignore_unsupported_perm(fs::set_permissions(
            dst,
            fs::Permissions::from_mode(meta.mode() & 0o7777),
        ))?;
        set_path_times(dst, &meta);
        mon.advance(0, src);
    } else if ft.is_file() {
        copy_file(src, dst, &meta, mon)?;
    }
    Ok(())
}

/// Deletes `path` without following symlinks (a link to a folder removes the
/// link, never the folder it points at). Missing paths are not an error.
pub fn remove_tree(path: &Path) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.is_dir() => fs::remove_dir_all(path),
        Ok(_) => fs::remove_file(path),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

/// Flushes the filesystem that holds `path` so the data is really on the
/// device (important before a USB stick is pulled out).
pub fn sync_filesystem(path: &Path) {
    let dir = if path.is_dir() {
        path
    } else {
        path.parent().unwrap_or(path)
    };
    if let Ok(f) = fs::File::open(dir) {
        unsafe {
            libc::syncfs(f.as_raw_fd());
        }
    }
}

fn same_device(a: &Path, b_parent: &Path) -> bool {
    match (fs::symlink_metadata(a), fs::metadata(b_parent)) {
        (Ok(x), Ok(y)) => x.dev() == y.dev(),
        _ => false,
    }
}

/// Moves `src` to `dst` (which must not exist). Uses rename on the same
/// filesystem; otherwise copies, flushes the destination, and only then
/// deletes the source, so an interrupted move never loses data.
pub fn move_path(src: &Path, dst: &Path, mon: &dyn Monitor) -> io::Result<()> {
    mon.wait_if_paused();
    if mon.cancelled() {
        return Err(cancelled_err());
    }
    if is_inside(dst, src) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            Message::key(MessageKey::FsopsErrorMoveIntoSelf).to_string(),
        ));
    }
    if fs::symlink_metadata(dst).is_ok() {
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            Message::key(MessageKey::FsopsErrorDestExists).to_string(),
        ));
    }
    match fs::rename(src, dst) {
        Ok(()) => {
            let (bytes, _) = measure(&[dst.to_path_buf()], &Silent);
            mon.advance(bytes, src);
            return Ok(());
        }
        Err(e) if e.raw_os_error() == Some(libc::EXDEV) => {}
        Err(e) => {
            // Some filesystems report a cross-device rename differently; only
            // fall back to copying when we really are on two devices.
            if same_device(src, dst.parent().unwrap_or(Path::new("/"))) {
                return Err(e);
            }
        }
    }
    copy_tree(src, dst, mon)?;
    sync_filesystem(dst);
    remove_tree(src)
}

/// A sibling name of `dst` that does not exist yet, for staging.
fn staging_name(dst: &Path, tag: &str) -> PathBuf {
    let parent = dst.parent().unwrap_or(Path::new("."));
    let base = dst
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let pid = std::process::id();
    for i in 0u32.. {
        let cand = parent.join(format!(".loaf-{}-{}-{}-{}", tag, pid, i, base));
        if fs::symlink_metadata(&cand).is_err() {
            return cand;
        }
    }
    unreachable!()
}

/// Replaces an existing `dst` with `src` (copied or moved) without ever
/// leaving the user with neither: the new data is staged next to `dst`, the
/// old item is set aside, the new one renamed in, and only then is the old
/// one deleted. Any failure restores the original.
pub fn replace(src: &Path, dst: &Path, is_move: bool, mon: &dyn Monitor) -> io::Result<()> {
    mon.wait_if_paused();
    if mon.cancelled() {
        return Err(cancelled_err());
    }
    if src == dst {
        return Ok(());
    }
    if is_inside(dst, src) || is_inside(src, dst) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            Message::key(MessageKey::FsopsErrorOverlap).to_string(),
        ));
    }
    let staged = staging_name(dst, "new");
    if is_move {
        move_path(src, &staged, mon)?;
    } else {
        copy_tree(src, &staged, mon)?;
    }
    let old = staging_name(dst, "old");
    if let Err(e) = fs::rename(dst, &old) {
        // Put things back the way they were.
        if is_move {
            let _ = move_path(&staged, src, &Silent);
        } else {
            let _ = remove_tree(&staged);
        }
        return Err(e);
    }
    if let Err(e) = fs::rename(&staged, dst) {
        let _ = fs::rename(&old, dst);
        if is_move {
            let _ = move_path(&staged, src, &Silent);
        } else {
            let _ = remove_tree(&staged);
        }
        return Err(e);
    }
    remove_tree(&old)
}

/// Replaces `dst` with a symlink to `src`. Refuses when `dst` already is
/// `src` (e.g. reached through a linked folder), which would otherwise
/// delete the source and leave a link pointing at itself.
pub fn replace_with_link(src: &Path, dst: &Path) -> io::Result<()> {
    if let (Ok(a), Ok(b)) = (fs::canonicalize(src), fs::canonicalize(dst)) {
        if a == b {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                Message::key(MessageKey::FsopsErrorSameItem).to_string(),
            ));
        }
    }
    let staged = staging_name(dst, "new");
    std::os::unix::fs::symlink(src, &staged)?;
    let old = staging_name(dst, "old");
    if let Err(e) = fs::rename(dst, &old) {
        let _ = fs::remove_file(&staged);
        return Err(e);
    }
    if let Err(e) = fs::rename(&staged, dst) {
        let _ = fs::rename(&old, dst);
        let _ = fs::remove_file(&staged);
        return Err(e);
    }
    remove_tree(&old)
}

/// Renames without ever replacing an existing `to` (fails with
/// `AlreadyExists` instead). A plain rename would silently replace an empty
/// folder or file that appeared at `to` meanwhile.
pub fn rename_noreplace(from: &Path, to: &Path) -> io::Result<()> {
    use std::os::unix::ffi::OsStrExt;
    let a = std::ffi::CString::new(from.as_os_str().as_bytes())?;
    let b = std::ffi::CString::new(to.as_os_str().as_bytes())?;
    let r = unsafe {
        libc::renameat2(
            libc::AT_FDCWD,
            a.as_ptr(),
            libc::AT_FDCWD,
            b.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if r == 0 {
        return Ok(());
    }
    let e = io::Error::last_os_error();
    match e.raw_os_error() {
        // Filesystem without RENAME_NOREPLACE support: best effort.
        Some(libc::EINVAL) | Some(libc::ENOSYS) | Some(libc::EOPNOTSUPP) => {
            if fs::symlink_metadata(to).is_ok() {
                return Err(io::Error::from(io::ErrorKind::AlreadyExists));
            }
            fs::rename(from, to)
        }
        _ => Err(e),
    }
}

/// Moves `from` into `dir` under `name`, or the first free "name (N)".
pub fn place_unique(from: &Path, dir: &Path, name: &str) -> io::Result<PathBuf> {
    loop {
        let to = unique_name(dir, name);
        match rename_noreplace(from, &to) {
            Ok(()) => return Ok(to),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
}

/// `dest/name`, or `dest/name (N).ext` when that is taken. Multi-part
/// extensions like `.tar.gz` stay together.
pub fn unique_name(dest: &Path, name: &str) -> PathBuf {
    let first = dest.join(name);
    if fs::symlink_metadata(&first).is_err() {
        return first;
    }
    let lower = name.to_lowercase();
    let multi = [".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2"];
    let split_at = multi
        .iter()
        .find(|s| lower.ends_with(*s) && name.len() > s.len())
        .map(|s| name.len() - s.len())
        .or_else(|| {
            // A leading dot is part of the name (".bashrc"), not an extension.
            name.rfind('.').filter(|&i| i > 0)
        })
        .unwrap_or(name.len());
    let (stem, ext) = name.split_at(split_at);
    for n in 2u32.. {
        let cand = dest.join(format!("{} ({}){}", stem, n, ext));
        if fs::symlink_metadata(&cand).is_err() {
            return cand;
        }
    }
    unreachable!()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn place_unique_never_replaces() {
        let d = std::env::temp_dir().join(format!("loaf-place-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("taken")).unwrap(); // empty dir: plain rename would replace it
        fs::create_dir_all(d.join("src")).unwrap();
        fs::write(d.join("src/f"), b"x").unwrap();
        assert!(rename_noreplace(&d.join("src"), &d.join("taken")).is_err());
        let to = place_unique(&d.join("src"), &d, "taken").unwrap();
        assert_eq!(to, d.join("taken (2)"));
        assert!(d.join("taken").is_dir() && d.join("taken (2)/f").is_file());
        let _ = fs::remove_dir_all(&d);
    }
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::sync::Arc;
    use std::time::Instant;

    fn tmpdir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-fsops-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn copies_tree_with_links_and_modes() {
        let d = tmpdir("copy");
        let src = d.join("src");
        fs::create_dir_all(src.join("sub")).unwrap();
        fs::write(src.join("a.txt"), b"hello").unwrap();
        fs::write(src.join("sub/b.bin"), vec![7u8; 3 * 1024 * 1024]).unwrap();
        fs::set_permissions(src.join("a.txt"), fs::Permissions::from_mode(0o640)).unwrap();
        std::os::unix::fs::symlink("a.txt", src.join("link")).unwrap();

        copy_tree(&src, &d.join("dst"), &Silent).unwrap();
        let dst = d.join("dst");
        assert_eq!(fs::read(dst.join("a.txt")).unwrap(), b"hello");
        assert_eq!(
            fs::read(dst.join("sub/b.bin")).unwrap().len(),
            3 * 1024 * 1024
        );
        assert_eq!(
            fs::read_link(dst.join("link")).unwrap(),
            PathBuf::from("a.txt")
        );
        let mode = fs::metadata(dst.join("a.txt"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o640);
        let src_m = fs::metadata(src.join("a.txt")).unwrap().mtime();
        assert_eq!(fs::metadata(dst.join("a.txt")).unwrap().mtime(), src_m);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn refuses_copy_into_itself() {
        let d = tmpdir("self");
        fs::create_dir_all(d.join("a")).unwrap();
        assert!(copy_tree(&d.join("a"), &d.join("a/inner"), &Silent).is_err());
        assert!(move_path(&d.join("a"), &d.join("a/inner"), &Silent).is_err());
        assert!(d.join("a").is_dir());
        fs::remove_dir_all(&d).unwrap();
    }

    struct CancelAfter {
        limit: u64,
        seen: AtomicU64,
        flag: AtomicBool,
    }
    impl Monitor for CancelAfter {
        fn cancelled(&self) -> bool {
            self.flag.load(Ordering::SeqCst)
        }
        fn advance(&self, bytes: u64, _c: &Path) {
            if self.seen.fetch_add(bytes, Ordering::SeqCst) + bytes >= self.limit {
                self.flag.store(true, Ordering::SeqCst);
            }
        }
    }

    #[test]
    fn cancelled_copy_leaves_nothing_behind() {
        let d = tmpdir("cancel");
        fs::create_dir_all(d.join("src")).unwrap();
        for i in 0..4 {
            fs::write(d.join(format!("src/f{}", i)), vec![1u8; 9 * 1024 * 1024]).unwrap();
        }
        let mon = CancelAfter {
            limit: 10 * 1024 * 1024,
            seen: AtomicU64::new(0),
            flag: AtomicBool::new(false),
        };
        let err = copy_tree(&d.join("src"), &d.join("dst"), &mon).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::Interrupted);
        assert!(!d.join("dst").exists());
        assert_eq!(fs::read_dir(d.join("src")).unwrap().count(), 4);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn replace_folder_swaps_instead_of_nesting() {
        let d = tmpdir("replace");
        fs::create_dir_all(d.join("a/photos")).unwrap();
        fs::write(d.join("a/photos/new.jpg"), b"new").unwrap();
        fs::create_dir_all(d.join("b/photos")).unwrap();
        fs::write(d.join("b/photos/old.jpg"), b"old").unwrap();

        replace(&d.join("a/photos"), &d.join("b/photos"), false, &Silent).unwrap();
        assert!(d.join("b/photos/new.jpg").exists());
        assert!(!d.join("b/photos/old.jpg").exists());
        assert!(!d.join("b/photos/photos").exists(), "must not nest");
        assert!(d.join("a/photos/new.jpg").exists(), "copy keeps source");
        // No staging leftovers.
        assert_eq!(fs::read_dir(d.join("b")).unwrap().count(), 1);

        replace(&d.join("a/photos"), &d.join("b/photos"), true, &Silent).unwrap();
        assert!(!d.join("a/photos").exists(), "move removes source");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn remove_tree_does_not_follow_links() {
        let d = tmpdir("rm");
        fs::create_dir_all(d.join("real")).unwrap();
        fs::write(d.join("real/keep"), b"x").unwrap();
        std::os::unix::fs::symlink(d.join("real"), d.join("link")).unwrap();
        remove_tree(&d.join("link")).unwrap();
        assert!(d.join("real/keep").exists());
        assert!(fs::symlink_metadata(d.join("link")).is_err());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn unique_names() {
        let d = tmpdir("uniq");
        fs::write(d.join("a.txt"), b"").unwrap();
        fs::write(d.join("x.tar.gz"), b"").unwrap();
        fs::write(d.join(".bashrc"), b"").unwrap();
        assert_eq!(unique_name(&d, "a.txt"), d.join("a (2).txt"));
        assert_eq!(unique_name(&d, "x.tar.gz"), d.join("x (2).tar.gz"));
        assert_eq!(unique_name(&d, ".bashrc"), d.join(".bashrc (2)"));
        assert_eq!(unique_name(&d, "free"), d.join("free"));
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn ignores_unsupported_permission_errors() {
        for code in [libc::EOPNOTSUPP, libc::ENOSYS, libc::EINVAL, libc::EPERM] {
            assert!(ignore_unsupported_perm(Err(io::Error::from_raw_os_error(code))).is_ok());
        }
        let fatal = ignore_unsupported_perm(Err(io::Error::from_raw_os_error(libc::EIO)));
        assert_eq!(fatal.unwrap_err().raw_os_error(), Some(libc::EIO));
    }

    /// Test monitor that can block in a checkpoint or after the first chunk.
    struct Pausable {
        pause: Arc<AtomicBool>,
        cancel: Arc<AtomicBool>,
        waiting: Arc<AtomicBool>,
        block_in_advance: bool,
        seen: AtomicU64,
    }

    impl Monitor for Pausable {
        fn cancelled(&self) -> bool {
            self.cancel.load(Ordering::SeqCst)
        }
        fn wait_if_paused(&self) {
            if self.block_in_advance {
                return;
            }
            if self.pause.load(Ordering::SeqCst) {
                self.waiting.store(true, Ordering::SeqCst);
                wait_while_paused(self, || self.pause.load(Ordering::SeqCst));
            }
        }
        fn advance(&self, bytes: u64, _c: &Path) {
            self.seen.fetch_add(bytes, Ordering::SeqCst);
            if self.block_in_advance && !self.waiting.swap(true, Ordering::SeqCst) {
                wait_while_paused(self, || self.pause.load(Ordering::SeqCst));
            }
        }
    }

    fn await_flag(flag: &Arc<AtomicBool>) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !flag.load(Ordering::SeqCst) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(
            flag.load(Ordering::SeqCst),
            "worker never reached the pause point"
        );
    }

    #[test]
    fn paused_copy_stalls_then_resumes() {
        let d = tmpdir("pause");
        fs::create_dir_all(d.join("src")).unwrap();
        fs::write(d.join("src/big"), vec![5u8; 32 * 1024 * 1024]).unwrap();
        let pause = Arc::new(AtomicBool::new(true));
        let cancel = Arc::new(AtomicBool::new(false));
        let waiting = Arc::new(AtomicBool::new(false));
        let mon = Pausable {
            pause: pause.clone(),
            cancel,
            waiting: waiting.clone(),
            block_in_advance: false,
            seen: AtomicU64::new(0),
        };
        let src = d.join("src");
        let dst = d.join("dst");
        let dst_check = dst.clone();
        let worker = std::thread::spawn(move || copy_tree(&src, &dst, &mon));
        await_flag(&waiting);
        assert!(
            !dst_check.exists(),
            "paused copy must not create the destination"
        );
        std::thread::sleep(Duration::from_millis(200));
        assert!(!dst_check.exists(), "paused copy must stay stalled");
        pause.store(false, Ordering::SeqCst);
        worker.join().unwrap().unwrap();
        assert_eq!(fs::read(d.join("dst/big")).unwrap().len(), 32 * 1024 * 1024);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn cancel_while_paused_exits_and_removes_partial_dest() {
        let d = tmpdir("pause-cancel");
        fs::create_dir_all(d.join("src")).unwrap();
        fs::write(d.join("src/big"), vec![6u8; 32 * 1024 * 1024]).unwrap();
        let pause = Arc::new(AtomicBool::new(true));
        let cancel = Arc::new(AtomicBool::new(false));
        let waiting = Arc::new(AtomicBool::new(false));
        let mon = Pausable {
            pause,
            cancel: cancel.clone(),
            waiting: waiting.clone(),
            block_in_advance: true,
            seen: AtomicU64::new(0),
        };
        let src = d.join("src");
        let dst = d.join("dst");
        let dst_check = dst.clone();
        let worker = std::thread::spawn(move || copy_tree(&src, &dst, &mon));
        await_flag(&waiting);
        assert!(
            dst_check.join("big").exists(),
            "first chunk must have been written"
        );
        cancel.store(true, Ordering::SeqCst);
        let err = worker.join().unwrap().unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::Interrupted);
        assert!(
            !dst_check.exists(),
            "cancelling while paused removes the partial destination"
        );
        assert_eq!(fs::read_dir(d.join("src")).unwrap().count(), 1);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn wait_while_paused_returns_on_cancel_without_resume() {
        let pause = Arc::new(AtomicBool::new(true));
        let cancel = Arc::new(AtomicBool::new(false));
        let mon = Pausable {
            pause: pause.clone(),
            cancel: cancel.clone(),
            waiting: Arc::new(AtomicBool::new(false)),
            block_in_advance: false,
            seen: AtomicU64::new(0),
        };
        let worker = std::thread::spawn(move || {
            wait_while_paused(&mon, || mon.pause.load(Ordering::SeqCst));
        });
        std::thread::sleep(Duration::from_millis(100));
        assert!(pause.load(Ordering::SeqCst), "still paused before cancel");
        cancel.store(true, Ordering::SeqCst);
        worker.join().unwrap(); // returns even though pause was never cleared
    }
}
