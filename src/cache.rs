//! Loaf's own disk cache under `$XDG_CACHE_HOME/loaf`: preview renders and
//! game cover art. It is kept under a size limit by deleting the least
//! recently used files first, and can be cleared from Settings.

use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Large enough for a few hundred PDF pages and layered image previews.
pub const LIMIT_BYTES: u64 = 512 * 1024 * 1024;
/// Pruning stops below the limit so the next few previews do not trigger it again.
const PRUNE_TARGET: u64 = LIMIT_BYTES / 4 * 3;
const PRUNE_INTERVAL: Duration = Duration::from_secs(30 * 60);

pub fn dir() -> PathBuf {
    crate::util::cache_home().join("loaf")
}

struct CacheFile {
    path: PathBuf,
    size: u64,
    last_used: i64,
}

fn collect(root: &Path, out: &mut Vec<CacheFile>) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if meta.is_dir() {
            collect(&entry.path(), out);
        } else if meta.is_file() {
            out.push(CacheFile {
                path: entry.path(),
                size: meta.len(),
                // Cached previews are read, not rewritten, so access time is
                // the better signal when the filesystem records it.
                last_used: meta.atime().max(meta.mtime()),
            });
        }
    }
}

pub fn size_in(root: &Path) -> u64 {
    let mut files = Vec::new();
    collect(root, &mut files);
    files.iter().map(|f| f.size).sum()
}

pub fn size() -> u64 {
    size_in(&dir())
}

/// Deletes the least recently used files when `root` is over `limit`.
/// Returns the number of bytes freed.
pub fn prune_in(root: &Path, limit: u64, target: u64) -> u64 {
    let mut files = Vec::new();
    collect(root, &mut files);
    let mut total: u64 = files.iter().map(|f| f.size).sum();
    if total <= limit {
        return 0;
    }
    files.sort_by_key(|f| f.last_used);
    let mut freed = 0;
    for file in files {
        if total <= target {
            break;
        }
        if fs::remove_file(&file.path).is_ok() {
            total -= file.size;
            freed += file.size;
        }
    }
    freed
}

/// Removes everything inside `root` but keeps the folder itself.
pub fn clear_in(root: &Path) -> u64 {
    let freed = size_in(root);
    let Ok(entries) = fs::read_dir(root) else {
        return 0;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let _ = if path.is_dir() && !path.is_symlink() {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
    }
    freed.saturating_sub(size_in(root))
}

pub fn clear() -> u64 {
    clear_in(&dir())
}

/// Prunes once at startup and then every half hour, off the GUI thread.
pub fn start_pruning() {
    let _ = std::thread::Builder::new()
        .name("loaf-cache-prune".into())
        .spawn(|| loop {
            prune_in(&dir(), LIMIT_BYTES, PRUNE_TARGET);
            std::thread::sleep(PRUNE_INTERVAL);
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-cache-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("sub")).unwrap();
        d
    }

    fn write(path: &Path, len: usize, age_secs: u64) {
        fs::write(path, vec![0u8; len]).unwrap();
        let when = std::time::SystemTime::now() - Duration::from_secs(age_secs);
        let f = fs::File::options().write(true).open(path).unwrap();
        f.set_times(fs::FileTimes::new().set_accessed(when).set_modified(when))
            .unwrap();
    }

    #[test]
    fn prune_removes_oldest_until_under_target() {
        let d = scratch("prune");
        write(&d.join("old"), 400, 3000);
        write(&d.join("sub/mid"), 400, 2000);
        write(&d.join("new"), 400, 10);
        let freed = prune_in(&d, 1000, 500);
        assert_eq!(freed, 800);
        assert!(!d.join("old").exists());
        assert!(!d.join("sub/mid").exists());
        assert!(d.join("new").exists());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn prune_leaves_cache_under_limit_alone() {
        let d = scratch("under");
        write(&d.join("a"), 100, 50);
        assert_eq!(prune_in(&d, 1000, 500), 0);
        assert!(d.join("a").exists());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn clear_empties_folder_but_keeps_it() {
        let d = scratch("clear");
        write(&d.join("a"), 100, 0);
        write(&d.join("sub/b"), 50, 0);
        assert_eq!(clear_in(&d), 150);
        assert!(d.exists());
        assert_eq!(size_in(&d), 0);
        let _ = fs::remove_dir_all(&d);
    }
}
