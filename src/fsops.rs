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

/// Hooks a transfer reports through. `cancelled` is polled between chunks.
pub trait Monitor {
    fn cancelled(&self) -> bool;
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

/// Total bytes and entry count below `paths` (symlinks are not followed).
pub fn measure(paths: &[PathBuf], mon: &dyn Monitor) -> (u64, u64) {
    let mut bytes = 0u64;
    let mut count = 0u64;
    let mut stack: Vec<PathBuf> = paths.to_vec();
    while let Some(p) = stack.pop() {
        if mon.cancelled() {
            break;
        }
        let Ok(meta) = fs::symlink_metadata(&p) else {
            continue;
        };
        count += 1;
        if meta.is_dir() {
            if let Ok(rd) = fs::read_dir(&p) {
                stack.extend(rd.flatten().map(|e| e.path()));
            }
        } else if meta.is_file() {
            bytes += meta.len();
        }
    }
    (bytes, count)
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
            output.set_permissions(fs::Permissions::from_mode(meta.mode() & 0o7777)),
        )?;
        set_times(output.as_raw_fd(), meta);
        preserve_xattrs(src, dst, preserve, warnings);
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
    if result.is_err() {
        // Leave no half-copied item behind; the source is untouched.
        let _ = remove_tree(dst);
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
    if mon.cancelled() {
        return Err(cancelled_err());
    }
    let meta = fs::symlink_metadata(src)?;
    let ft = meta.file_type();
    if ft.is_symlink() {
        let target = fs::read_link(src)?;
        std::os::unix::fs::symlink(&target, dst)?;
        preserve_owner(dst, &meta, preserve, warnings);
        set_path_times(dst, &meta);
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
        ignore_unsupported_perm(fs::set_permissions(
            dst,
            fs::Permissions::from_mode(meta.mode() & 0o7777),
        ))?;
        set_path_times(dst, &meta);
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
