use crate::fsops::{self, MeasureResult, Monitor};
use crate::util;
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SizeOutcome {
    pub text: String,
    pub state: &'static str,
}

fn normalize_non_symlink(p: &Path) -> PathBuf {
    match (p.parent(), p.file_name()) {
        (Some(parent), Some(name)) => fs::canonicalize(parent)
            .map(|c| c.join(name))
            .unwrap_or_else(|_| p.to_path_buf()),
        _ => fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf()),
    }
}

/// Deduplicates overlapping ancestor+descendant roots without discarding
/// descendants when an ancestor path is itself a symlink.
/// Returns `None` if `cancelled()` becomes true during normalization.
pub fn dedup_roots_cancellable(
    paths: &[PathBuf],
    cancelled: &dyn Fn() -> bool,
) -> Option<Vec<PathBuf>> {
    let mut symlinks = Vec::new();
    let mut real_roots: Vec<(usize, PathBuf, PathBuf)> = Vec::new();

    for p in paths {
        if cancelled() {
            return None;
        }
        let is_sym = fs::symlink_metadata(p)
            .map(|m| m.file_type().is_symlink())
            .unwrap_or(false);
        if is_sym {
            symlinks.push(p.clone());
        } else {
            let norm = normalize_non_symlink(p);
            let depth = norm.components().count();
            real_roots.push((depth, norm, p.clone()));
        }
    }

    real_roots.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));

    let mut kept_norms: BTreeSet<PathBuf> = BTreeSet::new();
    let mut out: Vec<PathBuf> = Vec::new();
    for (_depth, norm, orig) in real_roots {
        if cancelled() {
            return None;
        }
        if norm.ancestors().any(|a| kept_norms.contains(a)) {
            continue;
        }
        kept_norms.insert(norm);
        out.push(orig);
    }
    out.extend(symlinks);
    Some(out)
}

pub fn dedup_roots(paths: &[PathBuf]) -> Vec<PathBuf> {
    dedup_roots_cancellable(paths, &|| false).unwrap_or_default()
}

struct GenMonitor {
    gen: u64,
    current: Arc<AtomicU64>,
}

impl Monitor for GenMonitor {
    fn cancelled(&self) -> bool {
        self.current.load(Ordering::SeqCst) != self.gen
    }
    fn advance(&self, _bytes: u64, _current: &Path) {}
}

type DeliverFn = Box<dyn FnOnce(u64, Arc<AtomicU64>, SizeOutcome) + Send + Sync>;

struct SizeJob {
    gen: u64,
    paths: Vec<PathBuf>,
    dir_root: Option<PathBuf>,
    deliver: DeliverFn,
}

/// Decodes `/proc/self/mountinfo` octal escapes (e.g. `\040` -> `' '`, `\134` -> `'\\'`).
fn unescape_mountinfo_field(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\\' && i + 3 < bytes.len() {
            let d0 = bytes[i + 1];
            let d1 = bytes[i + 2];
            let d2 = bytes[i + 3];
            if (b'0'..=b'7').contains(&d0)
                && (b'0'..=b'7').contains(&d1)
                && (b'0'..=b'7').contains(&d2)
            {
                let val = ((d0 - b'0') << 6) | ((d1 - b'0') << 3) | (d2 - b'0');
                out.push(val);
                i += 4;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Returns `true` if `canonical_dir` exactly matches a decoded mount point (field 5)
/// in `/proc/self/mountinfo` content.
fn is_mount_root_in_mountinfo(content: &str, canonical_dir: &Path) -> bool {
    for line in content.lines() {
        if let Some(field5) = line.split(' ').nth(4) {
            let decoded = unescape_mountinfo_field(field5);
            if Path::new(&decoded) == canonical_dir {
                return true;
            }
        }
    }
    false
}

fn is_mount_root(dir: &Path) -> Option<PathBuf> {
    let canon = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let content = fs::read_to_string("/proc/self/mountinfo").ok()?;
    if is_mount_root_in_mountinfo(&content, &canon) {
        Some(canon)
    } else {
        None
    }
}

/// Coalescing, single-worker-per-lane background size calculator.
pub struct SizeLane {
    generation: Arc<AtomicU64>,
    in_flight: Arc<AtomicBool>,
    pending: Arc<Mutex<Option<SizeJob>>>,
}

impl Default for SizeLane {
    fn default() -> Self {
        Self::new()
    }
}

impl SizeLane {
    pub fn new() -> Self {
        Self {
            generation: Arc::new(AtomicU64::new(0)),
            in_flight: Arc::new(AtomicBool::new(false)),
            pending: Arc::new(Mutex::new(None)),
        }
    }

    pub fn generation(&self) -> &Arc<AtomicU64> {
        &self.generation
    }

    /// Cancels any in-flight or pending calculation.
    pub fn cancel(&self) {
        self.generation.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut guard) = self.pending.lock() {
            *guard = None;
        }
    }

    /// Submits `paths` for background measurement, cancelling any prior job
    /// and coalescing pending requests to at most one running worker.
    /// When `dir_root` is `Some` and resolves to a mount root, queries filesystem
    /// used space via `statvfs` instead of traversing the volume.
    pub fn request<F>(&self, paths: Vec<PathBuf>, dir_root: Option<PathBuf>, deliver: F)
    where
        F: FnOnce(u64, Arc<AtomicU64>, SizeOutcome) + Send + Sync + 'static,
    {
        let gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        if let Ok(mut guard) = self.pending.lock() {
            *guard = Some(SizeJob {
                gen,
                paths,
                dir_root,
                deliver: Box::new(deliver),
            });
        }

        if self
            .in_flight
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return;
        }

        let gen_ref = self.generation.clone();
        let in_flight = self.in_flight.clone();
        let pending = self.pending.clone();

        std::thread::spawn(move || loop {
            let job = {
                let mut guard = match pending.lock() {
                    Ok(g) => g,
                    Err(_) => {
                        in_flight.store(false, Ordering::SeqCst);
                        break;
                    }
                };
                match guard.take() {
                    Some(j) => j,
                    None => {
                        in_flight.store(false, Ordering::SeqCst);
                        break;
                    }
                }
            };

            if gen_ref.load(Ordering::SeqCst) != job.gen {
                continue;
            }

            if let Some(ref dir_root) = job.dir_root {
                if let Some(mount_path) = is_mount_root(dir_root) {
                    let outcome = match crate::drives::statvfs(&mount_path.to_string_lossy()) {
                        Some((total, free)) if total > 0 => SizeOutcome {
                            text: util::format_size(total.saturating_sub(free)),
                            state: "used",
                        },
                        _ => SizeOutcome {
                            text: String::new(),
                            state: "unavailable",
                        },
                    };
                    if gen_ref.load(Ordering::SeqCst) != job.gen {
                        continue;
                    }
                    (job.deliver)(job.gen, gen_ref.clone(), outcome);
                    continue;
                }
            }

            let is_cancelled = || gen_ref.load(Ordering::SeqCst) != job.gen;
            let Some(roots) = dedup_roots_cancellable(&job.paths, &is_cancelled) else {
                continue;
            };

            let mon = GenMonitor {
                gen: job.gen,
                current: gen_ref.clone(),
            };
            let res: MeasureResult = fsops::measure_detailed(&roots, &mon);
            if gen_ref.load(Ordering::SeqCst) != job.gen {
                continue;
            }

            let outcome = SizeOutcome {
                text: util::format_size(res.bytes),
                state: if res.had_errors { "partial" } else { "ready" },
            };
            (job.deliver)(job.gen, gen_ref.clone(), outcome);
        });
    }
}

impl Drop for SizeLane {
    fn drop(&mut self) {
        self.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};
    use std::sync::mpsc;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    struct TempDir(PathBuf);
    impl TempDir {
        fn new(tag: &str) -> Self {
            let n = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let p = std::env::temp_dir().join(format!("loaf_size_totals_{tag}_{n}"));
            fs::create_dir_all(&p).unwrap();
            Self(p)
        }
    }
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn nested_empty_and_symlinks() {
        let tmp = TempDir::new("nested");
        let empty = tmp.0.join("empty");
        fs::create_dir(&empty).unwrap();
        let sub = tmp.0.join("sub");
        fs::create_dir(&sub).unwrap();
        fs::write(sub.join("a.bin"), vec![1u8; 100]).unwrap();
        fs::write(sub.join(".hidden"), vec![2u8; 25]).unwrap();

        let outside = TempDir::new("outside");
        fs::write(outside.0.join("big.bin"), vec![3u8; 5000]).unwrap();
        symlink(&outside.0, sub.join("link_dir")).unwrap();

        let res_empty = fsops::measure_detailed(&[empty], &fsops::Silent);
        assert_eq!(res_empty.bytes, 0);
        assert!(!res_empty.had_errors);

        let res_sub = fsops::measure_detailed(&[sub], &fsops::Silent);
        assert_eq!(res_sub.bytes, 125);
        assert!(!res_sub.had_errors);
    }

    #[test]
    fn overlap_dedup_and_symlink_ancestor() {
        let tmp = TempDir::new("overlap");
        let dir = tmp.0.join("dir");
        let nested = dir.join("nested");
        fs::create_dir_all(&nested).unwrap();
        fs::write(nested.join("f.bin"), vec![0u8; 40]).unwrap();

        // Ancestor + descendant -> deduplicated to 40 bytes, not 80.
        let roots = dedup_roots(&[nested.clone(), dir.clone()]);
        assert_eq!(roots.len(), 1);
        let res = fsops::measure_detailed(&roots, &fsops::Silent);
        assert_eq!(res.bytes, 40);

        // Symlink ancestor + real descendant -> descendant is NOT discarded.
        let link = tmp.0.join("link");
        symlink(&dir, &link).unwrap();
        let roots_sym = dedup_roots(&[link, nested]);
        assert_eq!(roots_sym.len(), 2);
        let res_sym = fsops::measure_detailed(&roots_sym, &fsops::Silent);
        assert_eq!(res_sym.bytes, 40);
    }

    #[test]
    fn unreadable_dir_reports_partial() {
        let tmp = TempDir::new("perm");
        let locked = tmp.0.join("locked");
        fs::create_dir(&locked).unwrap();
        fs::write(locked.join("secret.bin"), vec![0u8; 10]).unwrap();
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();

        let res = fsops::measure_detailed(std::slice::from_ref(&locked), &fsops::Silent);
        let _ = fs::set_permissions(&locked, fs::Permissions::from_mode(0o755));
        if unsafe { libc::geteuid() } != 0 {
            assert!(res.had_errors);
        }
    }

    #[test]
    fn duplicate_roots_count_once() {
        let tmp = TempDir::new("duplicate");
        let file = tmp.0.join("data.bin");
        fs::write(&file, [0u8; 64]).unwrap();
        let roots = dedup_roots(&[file.clone(), file]);
        assert_eq!(roots.len(), 1);
        assert_eq!(fsops::measure_detailed(&roots, &fsops::Silent).bytes, 64);
    }

    #[test]
    fn cancelled_normalization_and_missing_content_are_not_exact_totals() {
        let tmp = TempDir::new("cancel");
        let missing = tmp.0.join("missing");
        assert!(dedup_roots_cancellable(std::slice::from_ref(&missing), &|| true).is_none());
        let result = fsops::measure_detailed(&[missing], &fsops::Silent);
        assert!(result.had_errors);
        assert_eq!(result.bytes, 0);
    }

    #[test]
    fn coalescing_and_stale_generation() {
        let tmp = TempDir::new("coalesce");
        let f1 = tmp.0.join("f1.bin");
        let f2 = tmp.0.join("f2.bin");
        fs::write(&f1, vec![0u8; 10]).unwrap();
        fs::write(&f2, vec![0u8; 2048]).unwrap();

        let lane = SizeLane::new();
        let (tx, rx) = mpsc::channel();
        lane.request(vec![f1], None, {
            let tx = tx.clone();
            move |g, cur, out| {
                let _ = tx.send((g, cur.load(Ordering::SeqCst), out));
            }
        });
        lane.request(vec![f2], None, move |g, cur, out| {
            let _ = tx.send((g, cur.load(Ordering::SeqCst), out));
        });

        let expected_generation = lane.generation().load(Ordering::SeqCst);
        let mut latest = None;
        for _ in 0..2 {
            let msg = rx.recv_timeout(Duration::from_secs(3)).unwrap();
            let is_cur = msg.0 == expected_generation && msg.1 == expected_generation;
            latest = Some(msg);
            if is_cur {
                break;
            }
        }
        let (g, cur, out) = latest.unwrap();
        assert_eq!(g, cur);
        assert_eq!(out.state, "ready");
        assert_eq!(out.text, util::format_size(2048));

        // Cancel invalidates generation.
        lane.cancel();
        assert_ne!(g, lane.generation().load(Ordering::SeqCst));
    }

    #[test]
    fn mountinfo_parser_handles_root_escapes_bind_and_nested() {
        let sample = "\
22 1 259:2 / / rw,relatime - ext4 /dev/nvme0n1p2 rw
35 22 8:17 / /run/media/astro/New\\040Volume rw,nosuid - ntfs3 /dev/sdb1 rw
36 22 8:18 / /mnt/back\\134slash rw,relatime - ext4 /dev/sdc1 rw
37 22 259:2 /home/astro/bind_src /mnt/bind_dst rw,relatime - ext4 /dev/nvme0n1p2 rw
";
        assert!(is_mount_root_in_mountinfo(sample, Path::new("/")));
        assert!(is_mount_root_in_mountinfo(
            sample,
            Path::new("/run/media/astro/New Volume")
        ));
        assert!(is_mount_root_in_mountinfo(
            sample,
            Path::new("/mnt/back\\slash")
        ));
        assert!(is_mount_root_in_mountinfo(
            sample,
            Path::new("/mnt/bind_dst")
        ));
        assert!(!is_mount_root_in_mountinfo(
            sample,
            Path::new("/run/media/astro/New Volume/Subdir")
        ));
        assert!(!is_mount_root_in_mountinfo(
            sample,
            Path::new("/home/astro/bind_src")
        ));
        assert!(!is_mount_root_in_mountinfo("", Path::new("/")));
    }

    #[test]
    fn mount_root_uses_filesystem_space_without_measuring_paths() {
        let lane = SizeLane::new();
        let (tx, rx) = mpsc::channel();
        lane.request(
            vec![PathBuf::from("/nonexistent-loaf-size-fixture")],
            Some(PathBuf::from("/")),
            move |_, _, out| {
                tx.send(out).unwrap();
            },
        );
        let out = rx.recv_timeout(std::time::Duration::from_secs(2)).unwrap();
        let (total, free) = crate::drives::statvfs("/").unwrap();
        assert_eq!(out.state, "used");
        assert_eq!(out.text, util::format_size(total.saturating_sub(free)));
    }

    #[test]
    fn ordinary_directory_keeps_recursive_content_total() {
        let tmp = TempDir::new("ordinary");
        let file = tmp.0.join("data.bin");
        fs::write(&file, [0u8; 64]).unwrap();
        let lane = SizeLane::new();
        let (tx, rx) = mpsc::channel();
        lane.request(vec![file], Some(tmp.0.clone()), move |_, _, out| {
            tx.send(out).unwrap();
        });
        let out = rx.recv_timeout(std::time::Duration::from_secs(2)).unwrap();
        assert_eq!(out.state, "ready");
        assert_eq!(out.text, util::format_size(64));
    }
}
