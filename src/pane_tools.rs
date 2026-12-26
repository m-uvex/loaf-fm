use std::collections::hash_map::DefaultHasher;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, File, FileType};
use std::hash::Hasher;
use std::io::{BufRead, BufReader, Read};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

const MAX_COMPARE: usize = 100_000;
const MAX_WALK: usize = 500_000;
const MAX_DEPTH: usize = 256;
const CHUNK: usize = 65_536;
const MAX_DIFF_IN: u64 = 10 * 1024 * 1024;
const MAX_DIFF_OUT: usize = 10 * 1024 * 1024;
const MAX_DIFF_ROWS: usize = 50_000;

/// Run `"compare"`, `"duplicates"`, or `"diff"` on local paths.
/// Rows: `[status, left_abs_or_empty, right_abs_or_empty, detail]`.
pub fn run(
    mode: &str,
    left: &str,
    right: &str,
    cancelled: &AtomicBool,
) -> Result<Vec<[String; 4]>, String> {
    check_cancel(cancelled)?;
    match mode {
        "compare" => compare(left, right, cancelled),
        "duplicates" => duplicates(left, right, cancelled),
        "diff" => diff(left, right, cancelled),
        _ => Err(format!("unsupported mode: {mode}")),
    }
}

fn check_cancel(c: &AtomicBool) -> Result<(), String> {
    if c.load(Ordering::Relaxed) {
        Err("cancelled".into())
    } else {
        Ok(())
    }
}

fn local_abs(raw: &str, label: &str) -> Result<PathBuf, String> {
    if !Path::new(raw).is_absolute() {
        return Err(format!("{label} must be a non-empty local path"));
    }
    fs::canonicalize(raw).map_err(|e| format!("invalid {label} '{raw}': {e}"))
}

fn folder(raw: &str, label: &str) -> Result<PathBuf, String> {
    let path = local_abs(raw, label)?;
    if !path.is_dir() {
        return Err(format!("{label} is not a directory: {}", path.display()));
    }
    Ok(path)
}

fn pstr(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

fn kind_tag(ft: FileType) -> u8 {
    if ft.is_file() {
        0
    } else if ft.is_dir() {
        1
    } else if ft.is_symlink() {
        2
    } else {
        3
    }
}

fn kind_name(ft: FileType) -> &'static str {
    match kind_tag(ft) {
        0 => "file",
        1 => "dir",
        2 => "symlink",
        _ => "other",
    }
}

fn read_dir_map(
    dir: &Path,
    c: &AtomicBool,
) -> Result<BTreeMap<std::ffi::OsString, (PathBuf, fs::Metadata)>, String> {
    let mut out = BTreeMap::new();
    for item in fs::read_dir(dir).map_err(|e| format!("read_dir '{}': {e}", dir.display()))? {
        check_cancel(c)?;
        if out.len() >= MAX_COMPARE {
            return Err(format!(
                "directory '{}' exceeds {MAX_COMPARE} entries",
                dir.display()
            ));
        }
        let entry = item.map_err(|e| format!("dir entry '{}': {e}", dir.display()))?;
        let path = entry.path();
        let meta =
            fs::symlink_metadata(&path).map_err(|e| format!("stat '{}': {e}", path.display()))?;
        out.insert(entry.file_name(), (path, meta));
    }
    Ok(out)
}

fn compare(left: &str, right: &str, c: &AtomicBool) -> Result<Vec<[String; 4]>, String> {
    let lmap = read_dir_map(&folder(left, "left")?, c)?;
    let mut rmap = read_dir_map(&folder(right, "right")?, c)?;
    let mut rows = Vec::new();
    for (name, (lp, lm)) in &lmap {
        check_cancel(c)?;
        let Some((rp, rm)) = rmap.remove(name) else {
            let detail = if lm.is_file() {
                format!("file ({} B)", lm.len())
            } else {
                kind_name(lm.file_type()).into()
            };
            rows.push(["left-only".into(), pstr(lp), String::new(), detail]);
            continue;
        };
        let (lft, rft) = (lm.file_type(), rm.file_type());
        if kind_tag(lft) != kind_tag(rft) {
            rows.push([
                "different".into(),
                pstr(lp),
                pstr(&rp),
                format!("{} vs {}", kind_name(lft), kind_name(rft)),
            ]);
        } else if lft.is_symlink() && fs::read_link(lp).ok() != fs::read_link(&rp).ok() {
            rows.push([
                "different".into(),
                pstr(lp),
                pstr(&rp),
                "symlink targets differ".into(),
            ]);
        } else if lft.is_file() {
            let (ls, rs) = (lm.len(), rm.len());
            match (lm.modified().ok(), rm.modified().ok()) {
                (Some(lt), Some(rt)) if lt > rt => rows.push([
                    "newer-left".into(),
                    pstr(lp),
                    pstr(&rp),
                    format!("{ls} B vs {rs} B"),
                ]),
                (Some(lt), Some(rt)) if rt > lt => rows.push([
                    "newer-right".into(),
                    pstr(lp),
                    pstr(&rp),
                    format!("{ls} B vs {rs} B"),
                ]),
                _ if ls != rs => rows.push([
                    "different".into(),
                    pstr(lp),
                    pstr(&rp),
                    format!("size {ls} B vs {rs} B"),
                ]),
                _ => {}
            }
        }
    }
    for (_, (rp, rm)) in rmap {
        check_cancel(c)?;
        let detail = if rm.is_file() {
            format!("file ({} B)", rm.len())
        } else {
            kind_name(rm.file_type()).into()
        };
        rows.push(["right-only".into(), String::new(), pstr(&rp), detail]);
    }
    Ok(rows)
}

// Entries can be replaced between enumeration and the content pass.
fn open_regular(path: &Path) -> Result<File, String> {
    let file = File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .map_err(|e| format!("open '{}': {e}", path.display()))?;
    if !file.metadata().map_err(|e| e.to_string())?.is_file() {
        return Err(format!("Not a regular file: {}", path.display()));
    }
    Ok(file)
}

fn stream_hash(path: &Path, c: &AtomicBool) -> Result<u64, String> {
    let mut f = open_regular(path)?;
    let mut buf = vec![0u8; CHUNK];
    let mut h = DefaultHasher::new();
    loop {
        check_cancel(c)?;
        let n = f
            .read(&mut buf)
            .map_err(|e| format!("read '{}': {e}", path.display()))?;
        if n == 0 {
            return Ok(h.finish());
        }
        h.write(&buf[..n]);
    }
}

fn read_chunk(f: &mut File, buf: &mut [u8], path: &Path) -> Result<usize, String> {
    let mut total = 0;
    while total < buf.len() {
        let n = f
            .read(&mut buf[total..])
            .map_err(|e| format!("read '{}': {e}", path.display()))?;
        if n == 0 {
            break;
        }
        total += n;
    }
    Ok(total)
}

fn bytes_equal(a: &Path, b: &Path, c: &AtomicBool) -> Result<bool, String> {
    let mut fa = open_regular(a)?;
    let mut fb = open_regular(b)?;
    let (mut ba, mut bb) = (vec![0u8; CHUNK], vec![0u8; CHUNK]);
    loop {
        check_cancel(c)?;
        let (na, nb) = (
            read_chunk(&mut fa, &mut ba, a)?,
            read_chunk(&mut fb, &mut bb, b)?,
        );
        if na != nb || ba[..na] != bb[..nb] {
            return Ok(false);
        }
        if na == 0 {
            return Ok(true);
        }
    }
}

fn duplicates(left: &str, right: &str, c: &AtomicBool) -> Result<Vec<[String; 4]>, String> {
    let mut stack = vec![(folder(left, "left")?, 0usize)];
    if !right.is_empty() {
        stack.push((folder(right, "right")?, 0));
    }
    let (mut by_size, mut seen, mut visited) =
        (BTreeMap::<u64, Vec<PathBuf>>::new(), HashSet::new(), 0usize);

    while let Some((p, depth)) = stack.pop() {
        check_cancel(c)?;
        if depth > MAX_DEPTH {
            return Err(format!("walk depth exceeded {MAX_DEPTH}"));
        }
        let meta = fs::symlink_metadata(&p).map_err(|e| format!("stat '{}': {e}", p.display()))?;
        let ft = meta.file_type();
        if !seen.insert((meta.dev(), meta.ino())) {
            continue;
        }
        if ft.is_file() {
            by_size.entry(meta.len()).or_default().push(p);
            continue;
        }
        if !ft.is_dir() {
            continue;
        }
        let mut kids = Vec::new();
        for item in fs::read_dir(&p).map_err(|e| format!("read_dir '{}': {e}", p.display()))? {
            check_cancel(c)?;
            visited += 1;
            if visited > MAX_WALK {
                return Err(format!("walk exceeded {MAX_WALK} entries"));
            }
            let path = item
                .map_err(|e| format!("dir entry '{}': {e}", p.display()))?
                .path();
            kids.push((path, depth + 1));
        }
        kids.sort_by(|a, b| b.0.cmp(&a.0));
        stack.extend(kids);
    }

    let mut rows = Vec::new();
    for (size, mut paths) in by_size {
        if paths.len() < 2 {
            continue;
        }
        paths.sort();
        // The hash only narrows the candidates. Verify every match byte for byte.
        let mut buckets: HashMap<u64, Vec<PathBuf>> = HashMap::new();
        for path in paths {
            let candidates = buckets.entry(stream_hash(&path, c)?).or_default();
            let mut matched = false;
            for original in candidates.iter() {
                if bytes_equal(original, &path, c)? {
                    if rows.len() >= MAX_COMPARE {
                        return Err("Too many duplicates. Choose a smaller folder.".into());
                    }
                    rows.push([
                        "duplicate".into(),
                        pstr(original),
                        pstr(&path),
                        format!("{size} bytes"),
                    ]);
                    matched = true;
                    break;
                }
            }
            if !matched {
                candidates.push(path);
            }
        }
    }
    rows.sort();
    Ok(rows)
}

fn text_file_abs(raw: &str, label: &str) -> Result<PathBuf, String> {
    let abs = local_abs(raw, label)?;
    let meta = fs::metadata(&abs).map_err(|e| format!("stat '{}': {e}", abs.display()))?;
    if !meta.is_file() {
        return Err(format!("{label} is not a regular file: {}", abs.display()));
    }
    if meta.len() > MAX_DIFF_IN {
        return Err(format!("{label} exceeds {MAX_DIFF_IN} bytes"));
    }
    let mut probe = [0u8; 8192];
    let n = File::open(&abs)
        .and_then(|mut f| f.read(&mut probe))
        .map_err(|e| format!("read '{}': {e}", abs.display()))?;
    if probe[..n].contains(&0) {
        return Err(format!("{label} is binary: {}", abs.display()));
    }
    Ok(abs)
}

fn reap_child(child: &mut Child, err_thread: Option<std::thread::JoinHandle<String>>) -> String {
    let _ = child.kill();
    let _ = child.wait();
    err_thread.and_then(|h| h.join().ok()).unwrap_or_default()
}

fn diff(left: &str, right: &str, c: &AtomicBool) -> Result<Vec<[String; 4]>, String> {
    let (l_abs, r_abs) = (text_file_abs(left, "left")?, text_file_abs(right, "right")?);
    check_cancel(c)?;
    let diff = crate::util::which("diff").ok_or("Install diffutils to compare text files.")?;
    let mut child = Command::new(diff)
        .args(["-u", "--"])
        .arg(&l_abs)
        .arg(&r_abs)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("spawn diff: {e}"))?;
    let stdout = child.stdout.take().ok_or("missing diff stdout")?;
    let err_thread = child.stderr.take().map(|se| {
        std::thread::spawn(move || {
            let mut s = String::new();
            let _ = se.take(4096).read_to_string(&mut s);
            s
        })
    });

    let (mut reader, mut line, mut bytes, mut rows, mut in_hunk) = (
        BufReader::new(stdout),
        String::new(),
        0usize,
        Vec::new(),
        false,
    );
    loop {
        if c.load(Ordering::Relaxed) {
            reap_child(&mut child, err_thread);
            return Err("cancelled".into());
        }
        line.clear();
        let n = match reader.read_line(&mut line) {
            Ok(n) => n,
            Err(e) => {
                reap_child(&mut child, err_thread);
                return Err(format!("diff decode error: {e}"));
            }
        };
        if n == 0 {
            break;
        }
        bytes += n;
        if bytes > MAX_DIFF_OUT || rows.len() >= MAX_DIFF_ROWS {
            reap_child(&mut child, err_thread);
            return Err("diff output exceeded limit".into());
        }
        let t = line.trim_end_matches(&['\r', '\n'][..]);
        let (status, detail) = if (!in_hunk && (t.starts_with("--- ") || t.starts_with("+++ ")))
            || t.starts_with("@@ ")
            || t.starts_with('\\')
        {
            if t.starts_with("@@ ") {
                in_hunk = true;
            }
            ("header", t)
        } else if let Some(s) = t.strip_prefix('+') {
            ("add", s)
        } else if let Some(s) = t.strip_prefix('-') {
            ("remove", s)
        } else if let Some(s) = t.strip_prefix(' ') {
            ("context", s)
        } else {
            ("header", t)
        };
        rows.push([status.into(), String::new(), String::new(), detail.into()]);
    }

    let status = child.wait().map_err(|e| format!("wait diff: {e}"))?;
    let stderr = err_thread.and_then(|h| h.join().ok()).unwrap_or_default();
    match status.code() {
        Some(0) | Some(1) => Ok(rows),
        code => Err(format!("diff exited {:?}: {}", code, stderr.trim())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::UNIX_EPOCH;

    struct Tmp(PathBuf);
    impl Tmp {
        fn new(tag: &str) -> Self {
            static ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let p = std::env::temp_dir().join(format!(
                "loaf_pt_{}_{}_{}",
                std::process::id(),
                tag,
                ID.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&p).unwrap();
            Self(p)
        }
        fn join(&self, r: &str) -> PathBuf {
            self.0.join(r)
        }
        fn s(&self) -> &str {
            self.0.to_str().unwrap()
        }
    }
    impl Drop for Tmp {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn validates_inputs_and_cancellation() {
        let off = AtomicBool::new(false);
        assert!(run("bad", "/tmp", "/tmp", &off).is_err());
        assert!(run("compare", "sftp://host/a", "/tmp", &off).is_err());
        assert!(run("diff", "", "/tmp", &off).is_err());
        assert!(run("duplicates", ".", "", &off).is_err());
        let d = Tmp::new("cancel");
        fs::write(d.join("file"), "data").unwrap();
        assert!(run("duplicates", &pstr(&d.join("file")), "", &off).is_err());
        assert!(run("compare", d.s(), d.s(), &AtomicBool::new(true))
            .unwrap_err()
            .contains("cancelled"));
    }

    #[test]
    fn compare_statuses_and_omits_equal() {
        let (l, r) = (Tmp::new("cl"), Tmp::new("cr"));
        fs::create_dir(l.join("same_dir")).unwrap();
        fs::create_dir(r.join("same_dir")).unwrap();
        fs::write(l.join("lo.txt"), b"1").unwrap();
        fs::write(r.join("ro.txt"), b"2").unwrap();
        fs::create_dir(l.join("km")).unwrap();
        fs::write(r.join("km"), b"x").unwrap();
        fs::write(l.join("newer.txt"), b"a").unwrap();
        File::open(l.join("newer.txt"))
            .unwrap()
            .set_modified(UNIX_EPOCH)
            .unwrap();
        fs::write(r.join("newer.txt"), b"b").unwrap();
        let (sm_l, sm_r) = (l.join("sm.txt"), r.join("sm.txt"));
        fs::write(&sm_l, b"short").unwrap();
        fs::write(&sm_r, b"longer").unwrap();
        for path in [sm_l, sm_r] {
            File::open(path).unwrap().set_modified(UNIX_EPOCH).unwrap();
        }
        let rows = run("compare", l.s(), r.s(), &AtomicBool::new(false)).unwrap();
        assert!(!rows.iter().any(|x| x[1].ends_with("same_dir")));
        assert!(rows
            .iter()
            .any(|x| x[0] == "left-only" && x[1].ends_with("lo.txt") && x[2].is_empty()));
        assert!(rows
            .iter()
            .any(|x| x[0] == "right-only" && x[1].is_empty() && x[2].ends_with("ro.txt")));
        assert!(rows
            .iter()
            .any(|x| x[0] == "different" && x[1].ends_with("km")));
        assert!(rows
            .iter()
            .any(|x| x[0] == "newer-right" && x[1].ends_with("newer.txt")));
        assert!(rows
            .iter()
            .any(|x| x[0] == "different" && x[1].ends_with("sm.txt")));
    }

    #[test]
    fn duplicates_skips_hardlinks_symlinks_and_distinct_sizes() {
        let (l, r) = (Tmp::new("dl"), Tmp::new("dr"));
        let (a, b) = (l.join("a.bin"), r.join("sub/b.bin"));
        fs::create_dir_all(b.parent().unwrap()).unwrap();
        fs::write(&a, b"duplicate payload").unwrap();
        fs::write(&b, b"duplicate payload").unwrap();
        fs::write(l.join("uniq.bin"), b"u").unwrap();
        fs::write(l.join("diff.bin"), b"DIFFERENT_PAYLOAD").unwrap();
        fs::hard_link(&a, l.join("hl.bin")).unwrap();
        std::os::unix::fs::symlink(&a, l.join("sl.bin")).unwrap();

        let rows = run("duplicates", l.s(), r.s(), &AtomicBool::new(false)).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0][0], "duplicate");
        assert!(rows[0][1].ends_with("a.bin") && rows[0][2].ends_with("b.bin"));
        assert_eq!(rows[0][3], "17 bytes");
    }

    #[test]
    fn diff_statuses_identical_and_rejects_binary() {
        let d = Tmp::new("df");
        let (f1, f2, bin) = (d.join("a.txt"), d.join("b.txt"), d.join("bin.dat"));
        fs::write(&f1, "c\nold\nd\n").unwrap();
        fs::write(&f2, "c\nnew\nd\n").unwrap();
        fs::write(&bin, b"abc\0def").unwrap();
        let off = AtomicBool::new(false);
        assert!(
            run("diff", f1.to_str().unwrap(), f1.to_str().unwrap(), &off)
                .unwrap()
                .is_empty()
        );
        assert!(run("diff", bin.to_str().unwrap(), f2.to_str().unwrap(), &off).is_err());

        let rows = run("diff", f1.to_str().unwrap(), f2.to_str().unwrap(), &off).unwrap();
        assert!(rows.iter().all(|r| r[1].is_empty() && r[2].is_empty()));
        assert!(rows
            .iter()
            .any(|r| r[0] == "header" && r[3].starts_with("@@")));
        assert!(rows.iter().any(|r| r[0] == "context" && r[3] == "c"));
        assert!(rows.iter().any(|r| r[0] == "remove" && r[3] == "old"));
        assert!(rows.iter().any(|r| r[0] == "add" && r[3] == "new"));
    }
}
