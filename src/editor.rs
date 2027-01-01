//! Reading and saving files for the editor tabs (v0.6 "open files in Loaf").
//!
//! Separate from Quick Look on purpose: Quick Look only ever reads the head
//! of a file, the editor needs the whole file, its modification time (to
//! notice changes made by other apps) and a safe way to write it back.

use serde::Serialize;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

/// Larger files only show their start and can't be edited: the text area
/// lays out the whole text at once, which would freeze the window.
pub const MAX_EDIT_BYTES: u64 = 8 * 1024 * 1024;
const LARGE_START: u64 = 1024 * 1024;

#[derive(Serialize, Default, Debug)]
pub struct OpenedFile {
    pub ok: bool,
    pub error: String,
    pub path: String,
    pub name: String,
    /// text | pdf | image | office | ...; see `kind_for`
    pub kind: String,
    /// Highlighting language ("rust", "markdown", "text", ...).
    pub language: String,
    pub text: String,
    pub binary: bool,
    pub too_large: bool,
    pub read_only: bool,
    /// "\r\n" when the file uses Windows line endings, else "\n".
    pub line_ending: String,
    pub mtime_ns: i64,
    pub size: u64,
    /// PDF only.
    pub page_count: u32,
    /// PDF only: [width, height] of each page as shown, in points.
    pub page_sizes: Vec<[f64; 2]>,
    /// Images only: whether the file can be saved in its own format.
    pub writable_format: bool,
}

#[derive(Serialize, Default, Debug)]
pub struct SaveResult {
    pub ok: bool,
    pub error: String,
    /// The file changed on disk since it was opened (and `force` was false).
    pub conflict: bool,
    pub mtime_ns: i64,
}

fn mtime_ns(meta: &fs::Metadata) -> i64 {
    meta.mtime() * 1_000_000_000 + meta.mtime_nsec()
}

fn ext_of(path: &Path) -> String {
    path.extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// What kind of tab a file opens as.
pub fn kind_for(path: &Path) -> &'static str {
    let ext = ext_of(path);
    match ext.as_str() {
        "pdf" => return "pdf",
        "epub" => return "epub",
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "svg" | "ico" | "avif" => return "image",
        "ttf" | "otf" | "woff" | "woff2" | "ttc" => return "font",
        "loaf" => return "loaf",
        _ => {}
    }
    if crate::binary::is_elf(path) {
        return "binary";
    }
    if crate::office::supported(path) {
        return "office";
    }
    if crate::listing::is_video_file(path) {
        return "video";
    }
    if crate::listing::is_audio_ext(&ext) {
        return "audio";
    }
    "text"
}

/// What a file would open as inside Loaf, or "" when Loaf can't show it
/// (archives browse as folders; other binaries go to their own apps).
pub fn openable_kind(path: &Path) -> &'static str {
    if path.is_dir() || crate::archive::is_archive(path) {
        return "";
    }
    let kind = kind_for(path);
    if kind != "text" {
        return kind;
    }
    if crate::info::preview_language_name(
        path.file_name().and_then(|n| n.to_str()).unwrap_or(""),
        &ext_of(path),
    ) != "text"
    {
        return "text";
    }
    // No known language: text when the start of the file has no NUL bytes.
    use std::io::Read;
    let mut buf = [0u8; 4096];
    match fs::File::open(path).and_then(|mut f| f.read(&mut buf)) {
        Ok(n) if !buf[..n].contains(&0) => "text",
        _ => "",
    }
}

pub fn language_for(path: &Path) -> String {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    crate::info::preview_language_name(name, &ext_of(path)).to_string()
}

/// Modification time in ns, or 0 when the file is gone.
pub fn stat_mtime(path: &Path) -> i64 {
    fs::metadata(path).map(|m| mtime_ns(&m)).unwrap_or(0)
}

/// The file, or its first `max` bytes up to the last whole line.
fn read_start(path: &Path, max: u64) -> std::io::Result<Vec<u8>> {
    use std::io::Read;
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(max + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() as u64 > max {
        let end = bytes.iter().rposition(|&b| b == b'\n');
        bytes.truncate(end.unwrap_or(max as usize));
    }
    Ok(bytes)
}

pub fn open(path: &Path) -> OpenedFile {
    let mut out = OpenedFile {
        path: path.to_string_lossy().to_string(),
        name: path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
        kind: kind_for(path).to_string(),
        language: language_for(path),
        line_ending: "\n".into(),
        ..Default::default()
    };
    let meta = match fs::metadata(path) {
        Ok(m) => m,
        Err(e) => {
            out.error = e.to_string();
            return out;
        }
    };
    if meta.is_dir() {
        out.error = "is a folder".into();
        return out;
    }
    out.size = meta.len();
    out.mtime_ns = mtime_ns(&meta);
    out.read_only = !is_writable(path);
    if out.kind == "pdf" {
        out.page_sizes = crate::info::document_page_sizes(path);
        out.page_count = out.page_sizes.len() as u32;
    }
    if out.kind == "image" {
        out.writable_format = crate::native::ffi::image_writable(&path.to_string_lossy());
    }
    if out.kind != "text" && out.kind != "loaf" {
        out.ok = true;
        return out;
    }
    if meta.len() > MAX_EDIT_BYTES {
        out.too_large = true;
        // A shortened text must never be saved over the whole file.
        out.read_only = true;
    }
    let shown = if out.too_large {
        LARGE_START
    } else {
        MAX_EDIT_BYTES
    };
    let bytes = match read_start(path, shown) {
        Ok(b) => b,
        Err(e) => {
            out.error = e.to_string();
            return out;
        }
    };
    if bytes.iter().take(8192).any(|b| *b == 0) {
        out.binary = true;
        out.read_only = true;
        out.ok = true;
        return out;
    }
    let text = match String::from_utf8(bytes) {
        Ok(t) => t,
        Err(e) => {
            // Not UTF-8: show it, but saving would mangle it.
            out.read_only = true;
            String::from_utf8_lossy(e.as_bytes()).to_string()
        }
    };
    if text.contains("\r\n") {
        out.line_ending = "\r\n".into();
        out.text = text.replace("\r\n", "\n");
    } else {
        out.text = text;
    }
    out.ok = true;
    out
}

fn is_writable(path: &Path) -> bool {
    use std::ffi::CString;
    let Ok(c) = CString::new(path.as_os_str().as_encoded_bytes()) else {
        return false;
    };
    unsafe { libc::access(c.as_ptr(), libc::W_OK) == 0 }
}

/// Saves `text` to `path`. `expected_mtime_ns` is the time from `open` (or
/// the last save); when the file changed since then the save is refused
/// with `conflict` unless `force` is set. Line endings are restored to
/// `line_ending`.
pub fn save(
    path: &Path,
    text: &str,
    line_ending: &str,
    expected_mtime_ns: i64,
    force: bool,
) -> SaveResult {
    let mut res = SaveResult::default();
    // Write through symlinks to the real file, keeping the link.
    let target: PathBuf = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let existing = fs::metadata(&target).ok();
    if let Some(meta) = &existing {
        if !force && expected_mtime_ns != 0 && mtime_ns(meta) != expected_mtime_ns {
            res.conflict = true;
            res.mtime_ns = mtime_ns(meta);
            return res;
        }
    }
    let data = if line_ending == "\r\n" {
        text.replace('\n', "\r\n")
    } else {
        text.to_string()
    };
    let result = write_file(&target, data.as_bytes());
    match result {
        Ok(()) => {
            res.ok = true;
            res.mtime_ns = stat_mtime(&target);
        }
        Err(e) => res.error = e.to_string(),
    }
    res
}

/// Replaces a file's contents (or creates it), through symlinks.
pub fn write_file(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let target = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let existing = fs::metadata(&target).ok();
    match &existing {
        // Hard-linked files must be written in place or the other links
        // would keep the old contents.
        Some(meta) if meta.nlink() > 1 => write_in_place(&target, data),
        _ => write_atomic(&target, data, existing.as_ref())
            .or_else(|_| write_in_place(&target, data)),
    }
}

/// "<name> (edited).<ext>" next to the source, numbered when taken.
pub fn edited_name(src: &Path, ext: &str) -> PathBuf {
    let dir = src.parent().unwrap_or(Path::new("/"));
    let stem = src
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "file".into());
    crate::fsops::unique_name(dir, &format!("{stem} (edited).{ext}"))
}

/// Temp file in the same folder, fsync, then rename over the original, so a
/// crash or full disk never leaves a half-written file.
fn write_atomic(
    target: &Path,
    data: &[u8],
    existing: Option<&fs::Metadata>,
) -> std::io::Result<()> {
    let dir = target.parent().unwrap_or(Path::new("."));
    let name = target
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| "file".into());
    let tmp = dir.join(format!(".{}.loaf-save-{}", name, std::process::id()));
    let result = (|| {
        let mut f = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp)?;
        f.write_all(data)?;
        f.sync_all()?;
        if let Some(meta) = existing {
            fs::set_permissions(&tmp, fs::Permissions::from_mode(meta.mode() & 0o7777))?;
            // Keep the owner when we can (root editing someone's file).
            let _ = std::os::unix::fs::chown(&tmp, Some(meta.uid()), Some(meta.gid()));
        }
        fs::rename(&tmp, target)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn write_in_place(target: &Path, data: &[u8]) -> std::io::Result<()> {
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .open(target)?;
    f.write_all(data)?;
    f.sync_all()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmpdir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-editor-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn large_files_show_their_start_read_only() {
        let d = tmpdir("large");
        let p = d.join("big.log");
        let line = "a line of a very long log file\n";
        let count = MAX_EDIT_BYTES as usize / line.len() + 1000;
        fs::write(&p, line.repeat(count)).unwrap();
        let f = open(&p);
        assert!(f.ok && f.too_large && f.read_only && !f.binary);
        assert!(f.text.len() as u64 > LARGE_START - 100);
        assert!(f.text.len() as u64 <= LARGE_START);
        assert!(f.text.ends_with("log file"), "cut at a whole line");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn open_and_save_round_trip() {
        let d = tmpdir("rt");
        let p = d.join("a.rs");
        fs::write(&p, "fn main() {}\n").unwrap();
        let o = open(&p);
        assert!(o.ok && !o.read_only && !o.binary);
        assert_eq!(o.language, "rust");
        assert_eq!(o.kind, "text");
        let r = save(&p, "fn main() { 1; }\n", &o.line_ending, o.mtime_ns, false);
        assert!(r.ok, "{:?}", r);
        assert_eq!(fs::read_to_string(&p).unwrap(), "fn main() { 1; }\n");
        assert!(
            fs::read_dir(&d).unwrap().count() == 1,
            "temp file left behind"
        );
    }

    #[test]
    fn keeps_crlf_and_permissions() {
        let d = tmpdir("crlf");
        let p = d.join("w.txt");
        fs::write(&p, "a\r\nb\r\n").unwrap();
        fs::set_permissions(&p, fs::Permissions::from_mode(0o640)).unwrap();
        let o = open(&p);
        assert_eq!(o.text, "a\nb\n");
        assert_eq!(o.line_ending, "\r\n");
        assert!(save(&p, "a\nb\nc\n", &o.line_ending, o.mtime_ns, false).ok);
        assert_eq!(fs::read(&p).unwrap(), b"a\r\nb\r\nc\r\n");
        assert_eq!(fs::metadata(&p).unwrap().mode() & 0o777, 0o640);
    }

    #[test]
    fn detects_external_change() {
        let d = tmpdir("conflict");
        let p = d.join("c.txt");
        fs::write(&p, "one").unwrap();
        let o = open(&p);
        std::thread::sleep(std::time::Duration::from_millis(20));
        fs::write(&p, "changed elsewhere").unwrap();
        let r = save(&p, "mine", "\n", o.mtime_ns, false);
        assert!(!r.ok && r.conflict);
        assert_eq!(fs::read_to_string(&p).unwrap(), "changed elsewhere");
        assert!(save(&p, "mine", "\n", o.mtime_ns, true).ok);
        assert_eq!(fs::read_to_string(&p).unwrap(), "mine");
    }

    #[test]
    fn saves_through_symlink() {
        let d = tmpdir("link");
        let real = d.join("real.txt");
        let link = d.join("link.txt");
        fs::write(&real, "x").unwrap();
        std::os::unix::fs::symlink(&real, &link).unwrap();
        let o = open(&link);
        assert!(save(&link, "y", "\n", o.mtime_ns, false).ok);
        assert!(fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(fs::read_to_string(&real).unwrap(), "y");
    }

    #[test]
    fn binary_and_kinds() {
        let d = tmpdir("bin");
        let p = d.join("b.dat");
        fs::write(&p, [0u8, 1, 2, 3]).unwrap();
        let o = open(&p);
        assert!(o.ok && o.binary && o.read_only);
        assert_eq!(kind_for(Path::new("x.PDF")), "pdf");
        assert_eq!(kind_for(Path::new("x.png")), "image");
        assert_eq!(kind_for(Path::new("x.loaf")), "loaf");
        assert_eq!(language_for(Path::new("README.md")), "markdown");
    }
}
