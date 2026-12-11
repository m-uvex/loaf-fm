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

/// Test-only failure injection. Production code never reads these, so adding
/// them changes no behaviour. Later fixes use these seams to simulate CIFS /
/// GVfs permission failures without a real NAS, root, or LD_PRELOAD.
#[cfg(test)]
pub(crate) mod test_inject {
    use std::io;
    use std::sync::atomic::{AtomicI32, AtomicU8, Ordering};

    pub static CHMOD_ERRNO: AtomicI32 = AtomicI32::new(0);
    pub static RENAME_ERRNO: AtomicI32 = AtomicI32::new(0);
    pub static STAT_ERRNO: AtomicI32 = AtomicI32::new(0);
    pub static SYNCFS_ERRNO: AtomicI32 = AtomicI32::new(0);
    /// 0 = detect from mount table, 1 = POSIX, 2 = non-POSIX (CIFS/FAT/GVfs).
    pub static FS_KIND: AtomicU8 = AtomicU8::new(0);

    pub fn reset() {
        CHMOD_ERRNO.store(0, Ordering::SeqCst);
        RENAME_ERRNO.store(0, Ordering::SeqCst);
        STAT_ERRNO.store(0, Ordering::SeqCst);
        SYNCFS_ERRNO.store(0, Ordering::SeqCst);
        FS_KIND.store(0, Ordering::SeqCst);
    }

    pub fn io_err(code: i32) -> io::Error {
        io::Error::from_raw_os_error(code)
    }
}

#[cfg(test)]
mod injection_tests {
    use super::test_inject as inject;

    #[test]
    fn injection_state_resets_to_zero() {
        inject::CHMOD_ERRNO.store(libc::EACCES, std::sync::atomic::Ordering::SeqCst);
        inject::FS_KIND.store(2, std::sync::atomic::Ordering::SeqCst);
        inject::reset();
        assert_eq!(
            inject::CHMOD_ERRNO.load(std::sync::atomic::Ordering::SeqCst),
            0
        );
        assert_eq!(inject::FS_KIND.load(std::sync::atomic::Ordering::SeqCst), 0);
    }

    #[test]
    fn injected_errno_keeps_raw_os_error() {
        let e = inject::io_err(libc::EPERM);
        assert_eq!(e.raw_os_error(), Some(libc::EPERM));
    }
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

#[cfg(test)]
thread_local! {
    /// Test-only errno injection for futimens/utimensat (thread-local so it
    /// cannot disturb other tests running in parallel).
    static TEST_TIMES_ERRNO: std::cell::Cell<i32> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
fn injected_times_errno() -> Option<i32> {
    let code = TEST_TIMES_ERRNO.with(|c| c.get());
    (code != 0).then_some(code)
}

/// A failed timestamp update is a metadata error, not a data error: the copied
/// bytes are valid and must not be cleaned up, but the failure is reported.
fn timestamp_error(path: &Path, e: io::Error) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{}: timestamps: {}", path.display(), e),
    )
}

fn is_metadata_error(e: &io::Error) -> bool {
    e.kind() == io::ErrorKind::Unsupported
}

fn set_times(fd: i32, meta: &fs::Metadata) -> io::Result<()> {
    #[cfg(test)]
    if let Some(code) = injected_times_errno() {
        return Err(io::Error::from_raw_os_error(code));
    }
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
    if unsafe { libc::futimens(fd, times.as_ptr()) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

fn set_path_times(path: &Path, meta: &fs::Metadata) -> io::Result<()> {
    #[cfg(test)]
    if let Some(code) = injected_times_errno() {
        return Err(io::Error::from_raw_os_error(code));
    }
    let c = CString::new(path.as_os_str().as_bytes())
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))?;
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
    if unsafe {
        libc::utimensat(
            libc::AT_FDCWD,
            c.as_ptr(),
            times.as_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } == 0
    {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

const CHUNK: usize = 8 * 1024 * 1024;

/// Test-only hook: create a squatter at `dst` after the absence check, to
/// exercise the race that `rename_noreplace` must refuse.
#[cfg(test)]
static TEST_MOVE_CONFLICT: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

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

/// Filesystem types that cannot store POSIX mode bits: CIFS/SMB without unix
/// extensions, FAT/exFAT/NTFS (including their FUSE mounts). The remote and
/// FUSE names mirror the exclusion list in `search.rs`; genuinely POSIX
/// network filesystems such as NFS stay strict.
fn is_non_posix_fs(fs: &str) -> bool {
    matches!(
        fs,
        "cifs"
            | "smbfs"
            | "smb3"
            | "vfat"
            | "fat"
            | "fat16"
            | "fat32"
            | "exfat"
            | "ntfs"
            | "ntfs-3g"
            | "msdos"
            | "umsdos"
    ) || fs.starts_with("fuse.")
}

/// Longest-prefix mount point for `path` in a `/proc/self/mounts` table.
/// Mount paths are octal-escaped there, so reuse the trash module's unescaper.
fn longest_mount<'a>(mounts: &'a str, path: &Path) -> Option<(PathBuf, &'a str)> {
    let mut best: Option<(usize, PathBuf, &'a str)> = None;
    for line in mounts.lines() {
        let mut parts = line.split_whitespace();
        let (Some(_), Some(mnt), Some(fs)) = (parts.next(), parts.next(), parts.next()) else {
            continue;
        };
        let mnt = PathBuf::from(crate::trash::unescape_mount(mnt));
        let len = mnt.as_os_str().as_bytes().len();
        if path.starts_with(&mnt) && best.as_ref().is_none_or(|(n, _, _)| len > *n) {
            best = Some((len, mnt, fs));
        }
    }
    best.map(|(_, mnt, fs)| (mnt, fs))
}

/// Filesystem holding `path`, or `None` when the mount table is unreadable or
/// has no matching entry (callers then stay strict).
fn path_fs(path: &Path) -> Option<String> {
    let mounts = fs::read_to_string("/proc/self/mounts").ok()?;
    longest_mount(&mounts, path).map(|(_, fs)| fs.to_string())
}

/// Only non-POSIX media tolerate the "operation not supported" errno family
/// from chmod. EACCES and EROFS are never ignored, on any filesystem.
fn perm_error_is_ignorable(errno: Option<i32>, non_posix: bool) -> bool {
    non_posix
        && matches!(
            errno,
            Some(libc::EOPNOTSUPP) | Some(libc::ENOSYS) | Some(libc::EINVAL) | Some(libc::EPERM)
        )
}

/// Attaches the failing path and its OS error number to a metadata failure.
fn perm_error(path: &Path, e: io::Error) -> io::Error {
    io::Error::new(e.kind(), format!("{}: {}", path.display(), e))
}

/// Best-effort permission preservation, gated by the destination filesystem.
fn ignore_unsupported_perm(path: &Path, res: io::Result<()>) -> io::Result<()> {
    match res {
        Ok(()) => Ok(()),
        Err(e)
            if perm_error_is_ignorable(
                e.raw_os_error(),
                path_fs(path).is_some_and(|fs| is_non_posix_fs(&fs)),
            ) =>
        {
            Ok(())
        }
        Err(e) => Err(perm_error(path, e)),
    }
}

/// Extra metadata a copy may preserve. Everything is off by default:
/// chown needs privileges and ACL/xattr support varies by filesystem, so a
/// caller must explicitly opt in and failures are reported per path.
#[derive(Clone, Copy, Default)]
pub struct Preserve {
    pub owner: bool,
    pub xattrs: bool,
    pub acl: bool,
}

fn c_path(path: &Path) -> io::Result<CString> {
    CString::new(path.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path contains a NUL byte"))
}

fn warn(warnings: &mut Vec<String>, path: &Path, what: &str, err: &io::Error) {
    let hint = if err.kind() == io::ErrorKind::PermissionDenied {
        " (needs elevated privileges / pkexec)"
    } else {
        ""
    };
    warnings.push(format!(
        "Could not preserve {} for {}: {}{}",
        what,
        path.to_string_lossy(),
        err,
        hint
    ));
}

/// Best-effort owner preservation. Called before chmod: chown clears setuid
/// and setgid bits, so the mode is applied again afterwards to keep them.
fn preserve_owner(dst: &Path, meta: &fs::Metadata, p: Preserve, warnings: &mut Vec<String>) {
    if !p.owner {
        return;
    }
    let res = c_path(dst).and_then(|c| {
        let r = unsafe {
            libc::fchownat(
                libc::AT_FDCWD,
                c.as_ptr(),
                meta.uid(),
                meta.gid(),
                libc::AT_SYMLINK_NOFOLLOW,
            )
        };
        if r == 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        }
    });
    if let Err(e) = res {
        warn(warnings, dst, "owner", &e);
    }
}

/// Best-effort extended-attribute preservation. POSIX ACLs are stored in the
/// `system.posix_acl_*` xattrs; those use XATTR_CREATE so an ACL already
/// inherited by the destination is never clobbered. Runs after chmod because
/// chmod rewrites the ACL entries.
fn preserve_xattrs(src: &Path, dst: &Path, p: Preserve, warnings: &mut Vec<String>) {
    if !p.xattrs && !p.acl {
        return;
    }
    let (Ok(sc), Ok(dc)) = (c_path(src), c_path(dst)) else {
        return;
    };
    // llistxattr returns the required size when the buffer is too small.
    let list_size = unsafe { libc::llistxattr(sc.as_ptr(), std::ptr::null_mut(), 0) };
    if list_size <= 0 {
        return;
    }
    let mut buf = vec![0u8; list_size as usize];
    let n = unsafe {
        libc::llistxattr(
            sc.as_ptr(),
            buf.as_mut_ptr() as *mut libc::c_char,
            buf.len(),
        )
    };
    if n <= 0 {
        return;
    }
    let mut warned = false;
    for raw in buf[..n as usize]
        .split(|&b| b == 0)
        .filter(|s| !s.is_empty())
    {
        let is_acl = raw.starts_with(b"system.posix_acl_");
        if (is_acl && !p.acl) || (!is_acl && !p.xattrs) {
            continue;
        }
        let Ok(name) = CString::new(raw) else {
            continue;
        };
        let size = unsafe { libc::lgetxattr(sc.as_ptr(), name.as_ptr(), std::ptr::null_mut(), 0) };
        if size <= 0 {
            continue;
        }
        let mut value = vec![0u8; size as usize];
        let got = unsafe {
            libc::lgetxattr(
                sc.as_ptr(),
                name.as_ptr(),
                value.as_mut_ptr() as *mut libc::c_void,
                value.len(),
            )
        };
        if got <= 0 {
            continue;
        }
        let flags = if is_acl { libc::XATTR_CREATE } else { 0 };
        let r = unsafe {
            libc::lsetxattr(
                dc.as_ptr(),
                name.as_ptr(),
                value.as_ptr() as *const libc::c_void,
                got as usize,
                flags,
            )
        };
        if r != 0 {
            let e = io::Error::last_os_error();
            // An existing ACL is intentional: inherit it, don't overwrite it.
            if e.raw_os_error() != Some(libc::EEXIST) && !warned {
                warn(warnings, dst, "extended attribute", &e);
                warned = true;
            }
        }
    }
}

fn copy_file(
    src: &Path,
    dst: &Path,
    meta: &fs::Metadata,
    mon: &dyn Monitor,
    preserve: Preserve,
    warnings: &mut Vec<String>,
) -> io::Result<()> {
    let mut input = fs::File::open(src)?;
    // create_new: never clobber something that appeared in the meantime.
    let mut output = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(dst)?;
    let result = copy_data(&mut input, &mut output, src, mon).and_then(|_| {
        preserve_owner(dst, meta, preserve, warnings);
        ignore_unsupported_perm(
            dst,
            output.set_permissions(fs::Permissions::from_mode(meta.mode() & 0o7777)),
        )?;
        set_times(output.as_raw_fd(), meta).map_err(|e| timestamp_error(src, e))?;
        preserve_xattrs(src, dst, preserve, warnings);
        Ok(())
    });
    if let Err(ref e) = result {
        // A metadata-only failure keeps the copied data; real data/cancel
        // failures still leave no partial destination behind.
        if !is_metadata_error(e) {
            drop(output);
            let _ = fs::remove_file(dst);
        }
    }
    result
}

/// Recursively copies `src` to `dst` (which must not exist). Symlinks are
/// copied as links, permissions and timestamps are kept. Special files
/// (sockets, fifos, devices) are skipped.
pub fn copy_tree(src: &Path, dst: &Path, mon: &dyn Monitor) -> io::Result<()> {
    copy_tree_impl(src, dst, mon, Preserve::default(), &mut Vec::new())
}

/// Same as `copy_tree`, but preserves the opt-in metadata and reports warnings
/// naming each path it could not fully preserve (the copy itself still succeeds).
pub fn copy_tree_preserving(
    src: &Path,
    dst: &Path,
    mon: &dyn Monitor,
    preserve: Preserve,
    warnings: &mut Vec<String>,
) -> io::Result<()> {
    copy_tree_impl(src, dst, mon, preserve, warnings)
}

fn copy_tree_impl(
    src: &Path,
    dst: &Path,
    mon: &dyn Monitor,
    preserve: Preserve,
    warnings: &mut Vec<String>,
) -> io::Result<()> {
    if is_inside(dst, src) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            Message::key(MessageKey::FsopsErrorCopyIntoSelf).to_string(),
        ));
    }
    let result = copy_tree_inner(src, dst, mon, preserve, warnings);
    if let Err(ref e) = result {
        // Leave no half-copied item behind on data/cancel errors; a metadata
        // failure keeps the already-copied data so nothing is lost.
        if !is_metadata_error(e) {
            let _ = remove_tree(dst);
        }
    }
    result
}

fn copy_tree_inner(
    src: &Path,
    dst: &Path,
    mon: &dyn Monitor,
    preserve: Preserve,
    warnings: &mut Vec<String>,
) -> io::Result<()> {
    mon.wait_if_paused();
    if mon.cancelled() {
        return Err(cancelled_err());
    }
    let meta = fs::symlink_metadata(src)?;
    let ft = meta.file_type();
    if ft.is_symlink() {
        let target = fs::read_link(src)?;
        std::os::unix::fs::symlink(&target, dst)?;
        preserve_owner(dst, &meta, preserve, warnings);
        set_path_times(dst, &meta).map_err(|e| timestamp_error(src, e))?;
        preserve_xattrs(src, dst, preserve, warnings);
        mon.advance(0, src);
    } else if ft.is_dir() {
        fs::create_dir(dst)?;
        // Keep the folder writable while filling it, apply the real mode after.
        let _ = fs::set_permissions(dst, fs::Permissions::from_mode(0o700));
        for entry in fs::read_dir(src)? {
            let entry = entry?;
            copy_tree_inner(
                &entry.path(),
                &dst.join(entry.file_name()),
                mon,
                preserve,
                warnings,
            )?;
        }
        // Chown only once the children exist, otherwise changing to another
        // uid would stop us creating them. Then re-apply the mode: chown clears
        // setuid/setgid bits.
        preserve_owner(dst, &meta, preserve, warnings);
        ignore_unsupported_perm(
            dst,
            fs::set_permissions(dst, fs::Permissions::from_mode(meta.mode() & 0o7777)),
        )?;
        set_path_times(dst, &meta).map_err(|e| timestamp_error(src, e))?;
        preserve_xattrs(src, dst, preserve, warnings);
        mon.advance(0, src);
    } else if ft.is_file() {
        copy_file(src, dst, &meta, mon, preserve, warnings)?;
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
/// device (important before a USB stick is pulled out). Failures are reported
/// to the caller instead of being silently discarded.
pub fn sync_filesystem(path: &Path) -> io::Result<()> {
    let dir = if path.is_dir() {
        path
    } else {
        path.parent().unwrap_or(path)
    };
    let f = fs::File::open(dir)?;
    if unsafe { libc::syncfs(f.as_raw_fd()) } < 0 {
        return check_syncfs(io::Error::last_os_error());
    }
    Ok(())
}

/// gvfs/FUSE mounts may not implement syncfs and answer EINVAL; that is not a
/// data error. Real write failures (EIO, ENOSPC, EROFS, …) must be reported.
fn check_syncfs(e: io::Error) -> io::Result<()> {
    if e.raw_os_error() == Some(libc::EINVAL) {
        Ok(())
    } else {
        Err(e)
    }
}

/// Moves `src` to `dst` (which must not exist). A no-replace rename prevents a
/// name that appears between the check and the rename from being clobbered;
/// only a genuine cross-device rename falls back to copy+delete, so any other
/// error is reported instead of silently copying and deleting the source.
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
    match fs::symlink_metadata(dst) {
        Ok(_) => {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                Message::key(MessageKey::FsopsErrorDestExists).to_string(),
            ));
        }
        // Only a confirmed absence means we may try to create the destination.
        // Denied/unreadable destinations are errors, never "free".
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    #[cfg(test)]
    if TEST_MOVE_CONFLICT.load(std::sync::atomic::Ordering::SeqCst)
        && dst
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with("race-"))
    {
        let _ = fs::write(dst, b"squatter");
    }
    match rename_noreplace(src, dst) {
        Ok(()) => {
            let (bytes, _) = measure(&[dst.to_path_buf()], &Silent);
            mon.advance(bytes, src);
            return Ok(());
        }
        Err(e) if e.raw_os_error() == Some(libc::EXDEV) => {}
        Err(e) => return Err(e),
    }
    copy_tree(src, dst, mon)?;
    sync_filesystem(dst)?;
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

/// Test-only injection points. The tags name the exact step that fails; a
/// thread-local keeps parallel tests from tripping over each other.
#[cfg(test)]
mod hooks {
    use std::cell::RefCell;
    thread_local! {
        pub static FAILS: RefCell<Vec<&'static str>> = const { RefCell::new(Vec::new()) };
    }
    pub fn fail(tag: &'static str) -> bool {
        FAILS.with(|f| f.borrow().contains(&tag))
    }
    pub fn set(tags: &[&'static str]) {
        FAILS.with(|f| *f.borrow_mut() = tags.to_vec());
    }
}

/// Returns an injected error at the named step in test builds; a no-op otherwise.
fn injected_failure(_tag: &'static str) -> io::Result<()> {
    #[cfg(test)]
    if hooks::fail(_tag) {
        return Err(io::Error::from_raw_os_error(libc::EIO));
    }
    Ok(())
}

/// Undo a half-finished replace. `old_exists` is false when the original
/// could not be set aside, so there is nothing to restore from there.
/// Returns the steps that failed (empty means a clean rollback).
fn restore_staging(
    staged: &Path,
    old: &Path,
    dst: &Path,
    src: &Path,
    is_move: bool,
    old_exists: bool,
) -> Vec<String> {
    let mut problems = Vec::new();
    if old_exists && fs::symlink_metadata(dst).is_err() {
        if let Err(e) = injected_failure("restore-old").and_then(|_| fs::rename(old, dst)) {
            problems.push(format!(
                "restore {} from {}: {}",
                dst.display(),
                old.display(),
                e
            ));
        }
    }
    let undo = if is_move {
        move_path(staged, src, &Silent).map(|_| ())
    } else {
        remove_tree(staged)
    };
    if let Err(e) = undo {
        problems.push(format!("undo staged copy {}: {}", staged.display(), e));
    }
    problems
}

/// A failed rollback strands data, so name both staging paths in the error:
/// the user can still recover either copy by hand.
fn replace_error(err: io::Error, staged: &Path, old: &Path, problems: &[String]) -> io::Error {
    if problems.is_empty() {
        return err;
    }
    io::Error::new(
        err.kind(),
        format!(
            "{}; rollback failed ({}); recoverable copies: staged {} and old {}",
            err,
            problems.join("; "),
            staged.display(),
            old.display()
        ),
    )
}

/// Replaces an existing `dst` with `src` (copied or moved) without ever
/// leaving the user with neither: the new data is staged next to `dst`, the
/// old item is set aside, the new one renamed in, and only then is the old
/// one deleted. A failure before the final rename restores the original;
/// deleting the old copy afterwards is only a warning because the new data
/// is already in place.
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
    if let Err(e) = rename_noreplace(dst, &old) {
        let problems = restore_staging(&staged, &old, dst, src, is_move, false);
        return Err(replace_error(e, &staged, &old, &problems));
    }
    if let Err(e) = injected_failure("staged-to-dst").and_then(|_| rename_noreplace(&staged, dst)) {
        let problems = restore_staging(&staged, &old, dst, src, is_move, true);
        return Err(replace_error(e, &staged, &old, &problems));
    }
    // The new data is at dst now. A stale old copy is recoverable, not a
    // failed transfer: report it and keep the successful result.
    if let Err(e) = injected_failure("old-delete").and_then(|_| remove_tree(&old)) {
        eprintln!(
            "loaf: replaced {} but could not remove old copy {}: {}",
            dst.display(),
            old.display(),
            e
        );
    }
    Ok(())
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
    if let Err(e) = rename_noreplace(dst, &old) {
        let _ = fs::remove_file(&staged);
        return Err(e);
    }
    if let Err(e) = rename_noreplace(&staged, dst) {
        let _ = rename_noreplace(&old, dst);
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
        // Filesystem without RENAME_NOREPLACE support: reserve the name by
        // checking it first. A narrow TOCTOU remains, but an unreadable
        // destination must fail instead of being treated as free.
        Some(libc::EINVAL) | Some(libc::ENOSYS) | Some(libc::EOPNOTSUPP) => {
            match fs::symlink_metadata(to) {
                Ok(_) => Err(io::Error::from(io::ErrorKind::AlreadyExists)),
                Err(e) if e.kind() == io::ErrorKind::NotFound => fs::rename(from, to),
                Err(e) => Err(e),
            }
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
    fn metadata_failure_keeps_partial_copy() {
        let d = tmpdir("metadata");
        let src = d.join("src");
        fs::create_dir_all(&src).unwrap();
        let payload = vec![42u8; 64 * 1024];
        fs::write(src.join("data.bin"), &payload).unwrap();

        TEST_TIMES_ERRNO.with(|c| c.set(libc::EPERM));
        let err = copy_tree(&src, &d.join("dst"), &Silent).unwrap_err();
        TEST_TIMES_ERRNO.with(|c| c.set(0));
        assert_eq!(err.kind(), io::ErrorKind::Unsupported);
        // Only metadata failed: the copied bytes must survive the cleanup.
        assert_eq!(fs::read(d.join("dst/data.bin")).unwrap(), payload);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn timestamp_error_is_reported() {
        let d = tmpdir("ts");
        let src = d.join("f");
        fs::write(&src, b"x").unwrap();
        let meta = fs::symlink_metadata(&src).unwrap();
        // fd -1 makes futimens fail for real, without touching the file.
        let raw = set_times(-1, &meta).unwrap_err();
        assert_eq!(raw.raw_os_error(), Some(libc::EBADF));
        let err = timestamp_error(&src, raw);
        assert_eq!(err.kind(), io::ErrorKind::Unsupported);
        let msg = err.to_string();
        assert!(msg.contains(&src.display().to_string()), "{msg}");
        assert!(msg.contains("(os error 9)"), "{msg}");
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
    fn replace_final_rename_failure_rolls_back() {
        let d = tmpdir("rollback");
        fs::write(d.join("src.txt"), b"new").unwrap();
        fs::write(d.join("dst.txt"), b"old").unwrap();
        hooks::set(&["staged-to-dst"]);
        let err = replace(&d.join("src.txt"), &d.join("dst.txt"), true, &Silent).unwrap_err();
        hooks::set(&[]);
        assert_eq!(err.raw_os_error(), Some(libc::EIO));
        assert_eq!(
            fs::read(d.join("dst.txt")).unwrap(),
            b"old",
            "original restored"
        );
        assert_eq!(
            fs::read(d.join("src.txt")).unwrap(),
            b"new",
            "new data kept"
        );
        assert!(!fs::read_dir(&d)
            .unwrap()
            .flatten()
            .any(|e| e.file_name().to_string_lossy().starts_with(".loaf-")));
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn replace_failed_rollback_names_both_staging_paths() {
        let d = tmpdir("stranded");
        fs::write(d.join("src.txt"), b"new").unwrap();
        fs::write(d.join("dst.txt"), b"old").unwrap();
        let dst = d.join("dst.txt");
        let staged = staging_name(&dst, "new");
        let old = staging_name(&dst, "old");
        hooks::set(&["staged-to-dst", "restore-old"]);
        let err = replace(&d.join("src.txt"), &dst, true, &Silent).unwrap_err();
        hooks::set(&[]);
        let msg = err.to_string();
        assert!(msg.contains(&staged.to_string_lossy().to_string()), "{msg}");
        assert!(msg.contains(&old.to_string_lossy().to_string()), "{msg}");
        // The staged copy was moved back to the source; the original is at old.
        assert_eq!(fs::read(d.join("src.txt")).unwrap(), b"new");
        assert_eq!(fs::read(&old).unwrap(), b"old");
        assert!(!dst.exists());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn replace_old_delete_failure_is_only_a_warning() {
        let d = tmpdir("old-left");
        fs::write(d.join("src.txt"), b"new").unwrap();
        fs::write(d.join("dst.txt"), b"old").unwrap();
        let dst = d.join("dst.txt");
        let old = staging_name(&dst, "old");
        hooks::set(&["old-delete"]);
        let result = replace(&d.join("src.txt"), &dst, false, &Silent);
        hooks::set(&[]);
        assert!(result.is_ok(), "new data is already at dst: {:?}", result);
        assert_eq!(fs::read(&dst).unwrap(), b"new");
        assert_eq!(fs::read(&old).unwrap(), b"old", "stale copy is recoverable");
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
    fn perm_policy_gates_by_fs_type() {
        // Longest prefix wins, and escaped mount paths are decoded like the
        // trash module does (`\040` is a space).
        let mounts = concat!(
            "/dev/root / ext4 rw 0 0\n",
            "/dev/sdb1 /mnt/na\\040share cifs rw 0 0\n",
            "/dev/sdb1 /mnt/na\\040share/sub vfat rw 0 0\n",
        );
        let (mnt, fs) = longest_mount(mounts, Path::new("/mnt/na share/sub/f.txt")).unwrap();
        assert_eq!(mnt, Path::new("/mnt/na share/sub"));
        assert_eq!(fs, "vfat");
        let (_, fs) = longest_mount(mounts, Path::new("/home/u/f")).unwrap();
        assert_eq!(fs, "ext4");
        // The root mount is a valid longest-prefix match for any absolute path.
        assert_eq!(
            longest_mount(mounts, Path::new("/elsewhere/f")).unwrap().1,
            "ext4"
        );

        for fs in ["cifs", "smb3", "vfat", "exfat", "ntfs", "fuse.sshfs"] {
            assert!(is_non_posix_fs(fs), "{fs} must be lenient");
        }
        for fs in ["ext4", "xfs", "btrfs", "nfs", "nfs4", "tmpfs", "unknown"] {
            assert!(!is_non_posix_fs(fs), "{fs} must stay strict");
        }

        // The "not supported" family is ignored only on non-POSIX media;
        // EACCES / EROFS / EIO are real failures everywhere.
        for errno in [libc::EOPNOTSUPP, libc::ENOSYS, libc::EINVAL, libc::EPERM] {
            assert!(perm_error_is_ignorable(Some(errno), true));
            assert!(!perm_error_is_ignorable(Some(errno), false));
        }
        for errno in [libc::EACCES, libc::EROFS, libc::EIO] {
            assert!(!perm_error_is_ignorable(Some(errno), true));
            assert!(!perm_error_is_ignorable(Some(errno), false));
        }
        assert!(!perm_error_is_ignorable(None, true));
    }

    #[test]
    fn metadata_error_names_path_and_errno() {
        let path = Path::new("/srv/share/na me.txt");
        let err = perm_error(path, io::Error::from_raw_os_error(libc::EACCES));
        let msg = err.to_string();
        assert!(msg.contains("/srv/share/na me.txt"), "{msg}");
        assert!(msg.contains("(os error 13)"), "{msg}");
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
    }

    #[test]
    fn move_reports_exdev_only_fallback() {
        // /dev/shm is tmpfs; /tmp is on another device on Linux, so a rename
        // between them really returns EXDEV and must use copy+delete.
        let shm = Path::new("/dev/shm");
        let probe = std::env::temp_dir().join(format!("loaf-exdev-probe-{}", std::process::id()));
        if !shm.is_dir()
            || fs::symlink_metadata(shm).map(|m| m.dev()).ok()
                == fs::symlink_metadata(std::env::temp_dir())
                    .map(|m| m.dev())
                    .ok()
        {
            return; // no cross-device pair available here
        }
        let src_dir = shm.join(format!("loaf-fsops-exdev-{}", std::process::id()));
        let _ = fs::remove_dir_all(&src_dir);
        let _ = fs::remove_dir_all(&probe);
        fs::create_dir_all(&src_dir).unwrap();
        fs::create_dir_all(&probe).unwrap();
        let src = src_dir.join("data.bin");
        let dst = probe.join("data.bin");
        fs::write(&src, vec![42u8; 4096]).unwrap();
        move_path(&src, &dst, &Silent).unwrap();
        assert_eq!(fs::read(&dst).unwrap(), vec![42u8; 4096]);
        assert!(
            fs::symlink_metadata(&src).is_err(),
            "source must be removed only after a complete cross-device copy"
        );
        fs::remove_dir_all(&src_dir).unwrap();
        fs::remove_dir_all(&probe).unwrap();
    }

    #[test]
    fn move_uses_noreplace_and_keeps_source_on_conflict() {
        let d = tmpdir("race");
        let src = d.join("src.txt");
        // Name must start with "race-" so the test-only squatter hook fires
        // only for this test, not for other move_path calls in the suite.
        let dst = d.join("race-taken.txt");
        fs::write(&src, b"incoming").unwrap();
        TEST_MOVE_CONFLICT.store(true, std::sync::atomic::Ordering::SeqCst);
        let err = move_path(&src, &dst, &Silent).unwrap_err();
        TEST_MOVE_CONFLICT.store(false, std::sync::atomic::Ordering::SeqCst);
        assert_eq!(err.kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(fs::read(&src).unwrap(), b"incoming", "source must survive");
        assert_eq!(
            fs::read(&dst).unwrap(),
            b"squatter",
            "conflict must survive"
        );
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn stat_error_is_not_absence() {
        let d = tmpdir("staterr");
        let src = d.join("src.txt");
        let locked = d.join("locked");
        fs::create_dir(&locked).unwrap();
        fs::write(&src, b"keep").unwrap();
        let dst = locked.join("dst.txt");
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();
        // Root bypasses mode bits; in that case there is no denial to test.
        let denied = matches!(
            fs::symlink_metadata(&dst),
            Err(e) if e.kind() == io::ErrorKind::PermissionDenied
        );
        if denied {
            let err = move_path(&src, &dst, &Silent).unwrap_err();
            assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
            assert_eq!(
                fs::read(&src).unwrap(),
                b"keep",
                "stat failure must not copy/delete"
            );
            assert!(fs::symlink_metadata(&dst).is_err());
        }
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o700)).unwrap();
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn syncfs_failure_is_reported() {
        // Only EINVAL (FUSE without syncfs support) is tolerated.
        for code in [libc::EIO, libc::ENOSPC, libc::EROFS] {
            let err = check_syncfs(io::Error::from_raw_os_error(code)).unwrap_err();
            assert_eq!(err.raw_os_error(), Some(code));
        }
        assert!(check_syncfs(io::Error::from_raw_os_error(libc::EINVAL)).is_ok());
        let d = tmpdir("syncfs");
        fs::write(d.join("f"), b"x").unwrap();
        sync_filesystem(&d.join("f")).unwrap();
        assert!(sync_filesystem(&d.join("missing/f")).is_err());
        fs::remove_dir_all(&d).unwrap();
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

    #[test]
    fn preserving_xattrs_is_opt_in_and_reports_paths() {
        fn set(path: &Path, value: &[u8]) -> bool {
            let Ok(c) = CString::new(path.as_os_str().as_bytes()) else {
                return false;
            };
            let name = CString::new("user.loaf_test").unwrap();
            unsafe {
                libc::setxattr(
                    c.as_ptr(),
                    name.as_ptr(),
                    value.as_ptr() as *const libc::c_void,
                    value.len(),
                    0,
                ) == 0
            }
        }
        fn get(path: &Path) -> Option<Vec<u8>> {
            let c = CString::new(path.as_os_str().as_bytes()).ok()?;
            let name = CString::new("user.loaf_test").ok()?;
            let n = unsafe { libc::getxattr(c.as_ptr(), name.as_ptr(), std::ptr::null_mut(), 0) };
            if n <= 0 {
                return None;
            }
            let mut buf = vec![0u8; n as usize];
            let got = unsafe {
                libc::getxattr(
                    c.as_ptr(),
                    name.as_ptr(),
                    buf.as_mut_ptr() as *mut libc::c_void,
                    buf.len(),
                )
            };
            if got <= 0 {
                None
            } else {
                buf.truncate(got as usize);
                Some(buf)
            }
        }

        let d = tmpdir("preserve");
        let src = d.join("src");
        fs::create_dir_all(&src).unwrap();
        fs::write(src.join("a.txt"), b"hello").unwrap();
        // user.* xattrs need no privileges; ACLs are read/written the same way.
        if !set(&src.join("a.txt"), b"abc") {
            // No support on this filesystem: only the opt-in default is testable.
            fs::remove_dir_all(&d).unwrap();
            return;
        }

        let mut warnings = Vec::new();
        copy_tree_preserving(
            &src,
            &d.join("plain"),
            &Silent,
            Preserve::default(),
            &mut warnings,
        )
        .unwrap();
        assert!(warnings.is_empty());
        assert_eq!(get(&d.join("plain/a.txt")), None);

        copy_tree_preserving(
            &src,
            &d.join("kept"),
            &Silent,
            Preserve {
                xattrs: true,
                ..Preserve::default()
            },
            &mut warnings,
        )
        .unwrap();
        assert!(warnings.is_empty(), "{warnings:?}");
        assert_eq!(get(&d.join("kept/a.txt")), Some(b"abc".to_vec()));
        fs::remove_dir_all(&d).unwrap();
    }
}
