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
use std::sync::Arc;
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

impl Criteria {
    /// Whether these alone narrow the results, so a search without any text
    /// is meaningful ("every video over 1 GB").
    pub fn narrows(&self) -> bool {
        self.sizes()
            || self.modified_after.is_some()
            || self.modified_before.is_some()
            || matches!(self.kind.as_str(), "files" | "folders")
    }

    fn sizes(&self) -> bool {
        self.min_size.is_some() || self.max_size.is_some()
    }

    fn accepts(&self, ft: &fs::FileType, is_dir: bool, meta: Option<&fs::Metadata>) -> bool {
        match self.kind.as_str() {
            "files" if !ft.is_file() => return false,
            "folders" if !is_dir => return false,
            _ => {}
        }
        // A folder's own inode size says nothing about what it holds.
        if self.sizes() && is_dir {
            return false;
        }
        let Some(m) = meta else { return true };
        self.min_size.is_none_or(|v| m.len() >= v)
            && self.max_size.is_none_or(|v| m.len() <= v)
            && self.modified_after.is_none_or(|v| m.mtime() >= v)
            && self.modified_before.is_none_or(|v| m.mtime() <= v)
    }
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

/// Whether subfolders of `root` are skipped because it is on a network drive.
pub fn is_shallow(root: &Path) -> bool {
    fs::metadata(root).is_ok_and(|m| excluded_devices().contains(&m.dev()))
}

/// How well a result fits, higher first: near the folder searched, then how
/// early and how completely the name matches, then how recently it changed.
/// The weights are the ones GNOME Files uses. `root` is `None` when searching
/// everywhere, where no place is nearer than another.
pub fn relevance(root: Option<&Path>, query_lower: &str, e: &Entry, now: i64) -> i64 {
    let depth = root
        .and_then(|r| Path::new(&e.path).strip_prefix(r).ok())
        .map(|rel| rel.components().count().saturating_sub(1) as i64);
    let near = match depth {
        Some(d) if d < 10 => 10_000 - 1_000 * d,
        _ => 0,
    };
    // Inside the folder itself the name alone decides.
    let recent = if depth == Some(0) {
        0
    } else {
        match (now - e.modified) / 86_400 {
            91.. => 0,
            31..=90 => 10,
            15..=30 => 30,
            8..=14 => 50,
            2..=7 => 70,
            _ => 100,
        }
    };
    let name = listing::fold_accents(&e.name_lower);
    let mut at = 0;
    let mut extra = 0;
    let mut hit = !query_lower.is_empty();
    for word in query_lower.split_whitespace() {
        match name.find(word) {
            Some(i) => {
                at = i;
                extra += name.len() - i - word.len();
            }
            None => hit = false,
        }
    }
    let name_fit = if hit {
        (500 - 10 * at as i64 - extra as i64 / 10).max(100)
    } else {
        0
    };
    near + recent + name_fit
}

/// Best match first; equal ones by name so the order never jumps around.
pub fn rank(entries: &mut [Arc<Entry>], root: Option<&Path>, text: &str) {
    let query = listing::lower_filter(text);
    let now = crate::util::now_secs();
    entries.sort_by_cached_key(|e| {
        (
            std::cmp::Reverse(relevance(root, &query, e, now)),
            e.name_lower.clone(),
            e.path.clone(),
        )
    });
}

fn name_matches(
    name: &str,
    size: u64,
    is_dir: bool,
    raw: &str,
    query_lower: &str,
    c: &Criteria,
    regex: Option<&PosixRegex>,
) -> bool {
    if c.regex {
        return raw.is_empty() || regex.is_some_and(|re| re.is_match(name));
    }
    if c.case_sensitive {
        return if listing::is_glob(raw) {
            listing::glob_match(raw, name)
        } else {
            raw.split_whitespace().all(|word| name.contains(word))
        };
    }
    listing::matches_query(query_lower, &name.to_lowercase(), size, is_dir)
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
    text_matches(&String::from_utf8_lossy(&buf), raw, needle_lower, c, regex)
}

/// Runs the search, calling `emit` with batches of matches (roughly every
/// 150 ms) until done, cancelled, or `max_results` is reached. Returns the
/// number of matches.
pub fn run(q: &Query, cancelled: &dyn Fn() -> bool, emit: &mut dyn FnMut(Vec<Entry>)) -> usize {
    run_with(q, &Criteria::default(), cancelled, emit)
}

/// Runs the search with extra size/date/type/case/regex criteria. The first
/// batch comes even when it is empty, so the caller knows when to replace the
/// previous results.
pub fn run_with(
    q: &Query,
    c: &Criteria,
    cancelled: &dyn Fn() -> bool,
    emit: &mut dyn FnMut(Vec<Entry>),
) -> usize {
    let raw = q.text.trim();
    let needle = raw.to_lowercase();
    let query_lower = listing::lower_filter(raw);
    if raw.is_empty() && !c.narrows() {
        return 0;
    }
    // An invalid pattern matches nothing instead of aborting the search.
    let regex = if c.regex {
        PosixRegex::new(raw, !c.case_sensitive)
    } else {
        None
    };
    let excluded = excluded_devices();
    let mut batch: Vec<Entry> = Vec::new();
    let mut total = 0usize;
    let mut last_emit = Instant::now();
    let mut emitted = false;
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
            let meta = e.metadata().ok();
            // Before any criteria: a folder that is not a result itself can
            // still hold some.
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
            let accepted = c.accepts(&ft, is_dir, meta.as_ref());
            let size = meta.as_ref().map_or(0, |m| m.len());
            let name_hit =
                accepted && name_matches(&name, size, is_dir, raw, &query_lower, c, regex.as_ref());
            let content_hit = accepted
                && !name_hit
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
            if (!batch.is_empty() || !emitted) && last_emit.elapsed() >= Duration::from_millis(150)
            {
                emit(std::mem::take(&mut batch));
                emitted = true;
                last_emit = Instant::now();
            }
        }
    }
    if (!batch.is_empty() || !emitted) && !cancelled() {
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
    fn criteria_reach_subfolders_and_work_without_text() {
        let d = std::env::temp_dir().join(format!("loaf-search-deep-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("a/b")).unwrap();
        fs::write(d.join("a/b/big.bin"), vec![b'x'; 9000]).unwrap();
        fs::write(d.join("a/notes.txt"), b"x").unwrap();
        let find = |text: &str, c: Criteria| {
            let mut found = Vec::new();
            let q = Query {
                text: text.into(),
                root: d.clone(),
                show_hidden: false,
                contents: false,
                max_results: 100,
            };
            run_with(&q, &c, &|| false, &mut |b| {
                found.extend(b.into_iter().map(|e| e.name))
            });
            found
        };
        let files = Criteria {
            kind: "files".into(),
            ..Default::default()
        };
        assert_eq!(find("notes", files.clone()), ["notes.txt"]);
        assert_eq!(find("", files), ["notes.txt", "big.bin"]);
        let big = Criteria {
            min_size: Some(4000),
            ..Default::default()
        };
        assert_eq!(find("", big), ["big.bin"], "folders have no size");
        assert_eq!(find("*.TXT", Criteria::default()), ["notes.txt"]);
        assert_eq!(find(">4kb", Criteria::default()), ["big.bin"]);
        assert!(find("", Criteria::default()).is_empty());
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn best_matches_come_first() {
        let entry = |path: &str, modified: i64| {
            let name = Path::new(path).file_name().unwrap().to_string_lossy();
            Arc::new(Entry {
                name: name.to_string(),
                name_lower: name.to_lowercase(),
                path: path.into(),
                modified,
                ..Default::default()
            })
        };
        let now = crate::util::now_secs();
        let mut v = vec![
            entry("/r/x/y/report.txt", now),
            entry("/r/my report.txt", 0),
            entry("/r/x/old report.txt", 0),
            entry("/r/report.txt", 0),
            entry("/r/x/new report.txt", now),
        ];
        rank(&mut v, Some(Path::new("/r")), "report");
        let order: Vec<_> = v.iter().map(|e| e.path.as_str()).collect();
        assert_eq!(
            order,
            [
                "/r/report.txt",
                "/r/my report.txt",
                "/r/x/new report.txt",
                "/r/x/old report.txt",
                "/r/x/y/report.txt",
            ]
        );
        rank(&mut v, None, "report");
        assert_eq!(v[0].path, "/r/x/y/report.txt", "recent beats near");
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
        assert_eq!(
            found,
            vec!["large.log".to_string()],
            "min size + files only"
        );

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
