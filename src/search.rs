//! Recursive file search for worker threads: matches names (and optionally
//! text contents), streams results in batches, stops when cancelled, and
//! stays on local filesystems.

use crate::listing::{self, Entry};
use serde::Deserialize;
use std::collections::HashSet;
use std::ffi::CString;
use std::fs;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

#[derive(Clone)]
pub struct Query {
    pub text: String,
    pub root: PathBuf,
    pub show_hidden: bool,
    /// Also look inside text files.
    pub contents: bool,
    pub max_results: usize,
}

/// Optional filters applied on top of the text query. Sizes are bytes and
/// dates are Unix seconds; QML converts human input before passing them here.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Criteria {
    pub min_size: Option<u64>,
    pub max_size: Option<u64>,
    pub modified_after: Option<i64>,
    pub modified_before: Option<i64>,
    /// "any" (default), "files" or "folders".
    #[serde(alias = "type")]
    pub kind: String,
    pub case_sensitive: bool,
    pub regex: bool,
}

/// POSIX extended regular expression via libc (no new Cargo dependency).
struct PosixRegex {
    raw: libc::regex_t,
}

impl PosixRegex {
    fn new(pattern: &str, icase: bool) -> Option<Self> {
        let pattern = CString::new(pattern).ok()?;
        let mut raw = std::mem::MaybeUninit::<libc::regex_t>::uninit();
        let mut flags = libc::REG_EXTENDED | libc::REG_NOSUB;
        if icase {
            flags |= libc::REG_ICASE;
        }
        // SAFETY: `raw` is a properly aligned, writable regex_t; regcomp
        // initialises it fully on success and we only use it afterwards.
        if unsafe { libc::regcomp(raw.as_mut_ptr(), pattern.as_ptr(), flags) } != 0 {
            return None;
        }
        Some(Self {
            raw: unsafe { raw.assume_init() },
        })
    }

    fn is_match(&self, text: &str) -> bool {
        let Ok(text) = CString::new(text) else {
            return false;
        };
        // SAFETY: `raw` is a compiled regex; nmatch=0 with a null pmatch is
        // valid because REG_NOSUB was set.
        unsafe { libc::regexec(&self.raw, text.as_ptr(), 0, std::ptr::null_mut(), 0) == 0 }
    }
}

impl Drop for PosixRegex {
    fn drop(&mut self) {
        // SAFETY: `raw` was successfully compiled and is freed exactly once.
        unsafe { libc::regfree(&mut self.raw) }
    }
}

/// Folders that are almost never what a person is searching for.
const NOISE: [&str; 9] = [
    ".git",
    "node_modules",
    "target",
    ".cache",
    ".direnv",
    "__pycache__",
    ".npm",
    ".cargo",
    ".rustup",
];

/// Device ids of mounts we must not descend into (network shares, FUSE
/// remotes, pseudo filesystems): a hung NFS server would freeze the search.
fn excluded_devices() -> HashSet<u64> {
    let mut out = HashSet::new();
    let Ok(m) = fs::read_to_string("/proc/self/mounts") else {
        return out;
    };
    for line in m.lines() {
        let mut p = line.split_whitespace();
        let (Some(_), Some(mnt), Some(fs)) = (p.next(), p.next(), p.next()) else {
            continue;
        };
        let remote = matches!(
            fs,
            "nfs"
                | "nfs4"
                | "cifs"
                | "smb3"
                | "smbfs"
                | "sshfs"
                | "9p"
                | "afs"
                | "ceph"
                | "glusterfs"
        ) || fs.starts_with("fuse.")
            && !matches!(fs, "fuse.ntfs-3g" | "fuse.ntfs" | "fuse.exfat");
        if remote || crate::trash::is_virtual_fs(fs) && fs != "tmpfs" {
            // Only stat the mount point itself; never anything below it.
            let mnt = crate::trash::unescape_mount(mnt);
            if let Ok(meta) = fs::symlink_metadata(&mnt) {
                out.insert(meta.dev());
            }
        }
    }
    out
}

fn text_matches(
    text: &str,
    raw: &str,
    needle_lower: &str,
    c: &Criteria,
    regex: Option<&PosixRegex>,
) -> bool {
    match regex {
        Some(re) => re.is_match(text),
        None if c.case_sensitive => text.contains(raw),
        None => text.to_lowercase().contains(needle_lower),
    }
}

fn file_contains(
    path: &Path,
    raw: &str,
    needle_lower: &str,
    size: u64,
    c: &Criteria,
    regex: Option<&PosixRegex>,
) -> bool {
    if size == 0 || size > 4 * 1024 * 1024 || raw.is_empty() {
        return false;
    }
    let Ok(mut f) = fs::File::open(path) else {
        return false;
    };
    let mut buf = Vec::with_capacity(size as usize);
    if f.read_to_end(&mut buf).is_err() {
        return false;
    }
    if buf.iter().take(8192).any(|b| *b == 0) {
        return false; // binary
    }
    text_matches(
        &String::from_utf8_lossy(&buf),
        raw,
        needle_lower,
        c,
        regex,
    )
}

/// Runs the search, calling `emit` with batches of matches (roughly every
/// 150 ms) until done, cancelled, or `max_results` is reached. Returns the
/// number of matches.
pub fn run(q: &Query, cancelled: &dyn Fn() -> bool, emit: &mut dyn FnMut(Vec<Entry>)) -> usize {
    run_with(q, &Criteria::default(), cancelled, emit)
}

/// Runs the search with extra size/date/type/case/regex criteria.
pub fn run_with(
    q: &Query,
    c: &Criteria,
    cancelled: &dyn Fn() -> bool,
    emit: &mut dyn FnMut(Vec<Entry>),
) -> usize {
    let raw = q.text.trim();
    let needle = raw.to_lowercase();
    if raw.is_empty() {
        return 0;
    }
    // An invalid pattern simply matches nothing instead of aborting the search.
    let regex = if c.regex {
        PosixRegex::new(raw, !c.case_sensitive)
    } else {
        None
    };
    let excluded = excluded_devices();
    let mut batch: Vec<Entry> = Vec::new();
    let mut total = 0usize;
    let mut last_emit = Instant::now();
    // Breadth-first so shallow (likely more relevant) hits come first.
    let mut queue = std::collections::VecDeque::from([(q.root.clone(), 0usize)]);
    let mut visited_dirs = HashSet::new();
    let empty = HashSet::new();
    while let Some((dir, depth)) = queue.pop_front() {
        if cancelled() || total >= q.max_results {
            break;
        }
        let Ok(rd) = fs::read_dir(&dir) else { continue };
        for e in rd.flatten() {
            if total >= q.max_results || cancelled() {
                break;
            }
            let name = e.file_name().to_string_lossy().to_string();
            if !q.show_hidden && name.starts_with('.') && !raw.starts_with('.') {
                continue;
            }
            let Ok(ft) = e.file_type() else { continue };
            let path = e.path();
            let is_dir = ft.is_dir() && !ft.is_symlink();
            if c.kind == "files" && !ft.is_file() {
                continue;
            }
            if c.kind == "folders" && !is_dir {
                continue;
            }
            let meta = e.metadata().ok();
            if let Some(m) = &meta {
                if c.min_size.is_some_and(|v| m.len() < v)
                    || c.max_size.is_some_and(|v| m.len() > v)
                    || c.modified_after.is_some_and(|v| m.mtime() < v)
                    || c.modified_before.is_some_and(|v| m.mtime() > v)
                {
                    continue;
                }
            }
            let name_hit = text_matches(&name, raw, &needle, c, regex.as_ref());
            if is_dir {
                if NOISE.contains(&name.as_str()) || depth >= 24 {
                    // still allow a direct name hit on the folder itself
                } else if let Some(m) = &meta {
                    let dev = m.dev();
                    if !excluded.contains(&dev) && visited_dirs.insert((dev, m.ino())) {
                        queue.push_back((path.clone(), depth + 1));
                    }
                }
            }
            let content_hit = !name_hit
                && q.contents
                && ft.is_file()
                && meta
                    .as_ref()
                    .map(|m| file_contains(&path, raw, &needle, m.len(), c, regex.as_ref()))
                    .unwrap_or(false);
            if name_hit || content_hit {
                if let Some(mut entry) = listing::entry_for(&path, &name, &empty) {
                    entry.detail = dir.to_string_lossy().to_string();
                    batch.push(entry);
                    total += 1;
                }
            }
            if !batch.is_empty() && last_emit.elapsed() >= Duration::from_millis(150) {
                emit(std::mem::take(&mut batch));
                last_emit = Instant::now();
            }
        }
    }
    if !batch.is_empty() && !cancelled() {
        emit(batch);
    }
    total
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_names_contents_and_respects_hidden() {
        let d = std::env::temp_dir().join(format!("loaf-search-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("a/b/c")).unwrap();
        fs::create_dir_all(d.join(".secret")).unwrap();
        fs::create_dir_all(d.join("node_modules/report")).unwrap();
        fs::write(d.join("a/b/c/Report-2024.pdf"), b"x").unwrap();
        fs::write(d.join("a/notes.txt"), b"the quarterly REPORT is due").unwrap();
        fs::write(d.join(".secret/report.md"), b"x").unwrap();
        fs::write(d.join("node_modules/report/x"), b"x").unwrap();
        let mut found = Vec::new();
        let q = Query {
            text: "report".into(),
            root: d.clone(),
            show_hidden: false,
            contents: false,
            max_results: 100,
        };
        run(&q, &|| false, &mut |b| {
            found.extend(b.into_iter().map(|e| e.name))
        });
        found.sort();
        assert_eq!(
            found,
            vec!["Report-2024.pdf"],
            "hidden folders and node_modules are skipped"
        );

        let mut found = Vec::new();
        let q = Query {
            contents: true,
            show_hidden: true,
            ..q
        };
        run(&q, &|| false, &mut |b| {
            found.extend(b.into_iter().map(|e| e.name))
        });
        assert!(found.contains(&"notes.txt".to_string()));
        assert!(found.contains(&"report.md".to_string()));

        let mut n = 0;
        let q = Query {
            max_results: 1,
            ..q
        };
        run(&q, &|| false, &mut |b| n += b.len());
        assert_eq!(n, 1);
        let mut n = 0;
        run(&q, &|| true, &mut |b| n += b.len());
        assert_eq!(n, 0, "cancelled search emits nothing");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn criteria_filter_size_type_case_and_regex() {
        let d = std::env::temp_dir().join(format!("loaf-search-criteria-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("subdir")).unwrap();
        fs::write(d.join("small.log"), b"abc").unwrap();
        fs::write(d.join("large.log"), vec![b'x'; 2048]).unwrap();
        fs::write(d.join("MiXeD.log"), b"x").unwrap();

        let base = Query {
            text: "log".into(),
            root: d.clone(),
            show_hidden: false,
            contents: false,
            max_results: 100,
        };
        let mut found = Vec::new();
        run_with(
            &base,
            &Criteria {
                min_size: Some(1024),
                kind: "files".into(),
                ..Default::default()
            },
            &|| false,
            &mut |b| found.extend(b.into_iter().map(|e| e.name)),
        );
        assert_eq!(found, vec!["large.log".to_string()], "min size + files only");

        let folders = Query {
            text: "sub".into(),
            ..base.clone()
        };
        let mut found = Vec::new();
        run_with(
            &folders,
            &Criteria {
                kind: "folders".into(),
                ..Default::default()
            },
            &|| false,
            &mut |b| found.extend(b.into_iter().map(|e| e.name)),
        );
        assert_eq!(found, vec!["subdir".to_string()], "folders only");

        let mixed = Query {
            text: "mixed".into(),
            ..base.clone()
        };
        let mut found = Vec::new();
        run_with(
            &mixed,
            &Criteria {
                case_sensitive: true,
                ..Default::default()
            },
            &|| false,
            &mut |b| found.extend(b.into_iter().map(|e| e.name)),
        );
        assert!(found.is_empty(), "case sensitive rejects MiXeD.log");

        let mut found = Vec::new();
        run_with(
            &mixed,
            &Criteria {
                regex: true,
                ..Default::default()
            },
            &|| false,
            &mut |b| found.extend(b.into_iter().map(|e| e.name)),
        );
        assert_eq!(
            found,
            vec!["MiXeD.log".to_string()],
            "regex is case-insensitive by default"
        );

        fs::remove_dir_all(&d).unwrap();
    }
}
