//! Quick Look previews and the Properties dialog data.

use crate::message::{Message, MessageKey};
use crate::{archive, listing, native, util};
use serde::Serialize;
use std::fs;
use std::io::Read;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;

/// How much of a text file the preview reads (never the whole file).
const PREVIEW_BYTES: u64 = 256 * 1024;

/// Cap on archive members sent to the Quick Look browser.
const ARCHIVE_PREVIEW_LIMIT: usize = 600;

#[derive(Serialize, Default)]
pub struct QuickLookEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub icon: String,
    pub thumb_id: String,
    pub image_url: String,
}

/// One row of the Quick Look archive tree, in depth-first order.
#[derive(Debug, Serialize, Default)]
pub struct QuickLookArchiveEntry {
    pub name: String,
    /// Full member path inside the archive (used to build `archive://` URLs).
    pub path: String,
    pub is_dir: bool,
    pub icon: String,
    pub size_str: String,
    pub modified: String,
    /// Nesting level, 0 for top-level members.
    pub depth: u32,
}

#[derive(Serialize, Default)]
pub struct QuickLook {
    pub name: String,
    pub path: String,
    /// image | gif | video | audio | text | media | thumbnail | archive | folder | none
    pub kind: String,
    pub language: String,
    pub text: String,
    pub truncated: bool,
    pub image_url: String,
    /// Local file URL used for playable media (video/gif/audio).
    pub media_url: String,
    /// For "thumbnail" kind: id for image://thumb/ (video, pdf, font...).
    pub thumb_id: String,
    pub size_str: String,
    pub modified: i64,
    pub mime: String,
    pub note: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub page_count: u32,
    pub entries: Vec<QuickLookEntry>,
    pub archive_entries: Vec<QuickLookArchiveEntry>,
    pub archive_file_count: u32,
    pub archive_folder_count: u32,
    pub archive_size_str: String,
    pub archive_encrypted: bool,
}

pub fn preview_language_name(name: &str, ext: &str) -> &'static str {
    let by_ext = preview_language(ext);
    if by_ext != "text" {
        return by_ext;
    }
    match name.to_ascii_lowercase().as_str() {
        "makefile" | "gnumakefile" | "dockerfile" | "justfile" | "cmakelists.txt"
        | "vagrantfile" => "shell",
        ".bashrc" | ".zshrc" | ".bash_profile" | ".profile" | ".zprofile" | ".env"
        | ".env.local" => "shell",
        ".gitignore" | ".gitattributes" | ".editorconfig" | ".npmrc" => "yaml",
        _ => "text",
    }
}

pub fn preview_language(ext: &str) -> &'static str {
    match ext {
        "md" | "markdown" | "mdown" | "mkd" | "mkdn" | "mdwn" | "mdx" | "rmd" | "qmd" => "markdown",
        "rs" => "rust",
        "py" | "pyw" => "python",
        "js" | "mjs" | "cjs" | "ts" | "jsx" | "tsx" => "javascript",
        "c" | "h" => "c",
        "cpp" | "cc" | "cxx" | "hpp" | "hh" | "hxx" => "cpp",
        "java" | "kt" | "kts" | "scala" | "groovy" | "gradle" => "java",
        "go" => "go",
        "sh" | "bash" | "zsh" | "fish" | "nu" | "ps1" | "bat" | "cmd" => "shell",
        "nix" => "nix",
        "lua" => "lua",
        "sql" => "sql",
        "pl" | "pm" => "perl",
        "asm" | "s" => "asm",
        "diff" | "patch" => "diff",
        "prisma" => "c_like",
        "gd" => "python",
        "html" | "htm" | "xml" | "svg" | "qml" | "xhtml" | "vue" | "svelte" | "astro" => "markup",
        "css" | "scss" | "sass" | "less" => "css",
        "json" | "json5" | "jsonc" => "json",
        "yaml" | "yml" | "toml" | "ini" | "conf" | "cfg" | "properties" | "env" => "yaml",
        "rb" | "php" | "swift" | "hs" | "ml" | "ex" | "exs" | "erl" | "clj" | "zig" | "dart"
        | "r" | "jl" | "cs" | "fs" | "nim" | "cr" | "v" | "d" | "elm" | "purs" | "sol"
        | "proto" | "graphql" | "gql" | "tf" | "hcl" | "glsl" | "vert" | "frag" | "wgsl"
        | "cmake" | "make" | "meson" => "c_like",
        _ => "text",
    }
}

/// Reads the head of a file; (text, truncated, looks_binary).
pub fn read_head(path: &Path) -> (String, bool, bool) {
    let Ok(f) = fs::File::open(path) else {
        return (String::new(), false, false);
    };
    let len = f.metadata().map(|m| m.len()).unwrap_or(0);
    let mut buf = Vec::with_capacity(PREVIEW_BYTES.min(len) as usize);
    if f.take(PREVIEW_BYTES).read_to_end(&mut buf).is_err() {
        return (String::new(), false, false);
    }
    let binary = buf.iter().take(8192).any(|b| *b == 0);
    if binary {
        return (String::new(), len > PREVIEW_BYTES, true);
    }
    // Don't cut a multi-byte character in half at the end.
    let mut end = buf.len();
    if let Err(e) = std::str::from_utf8(&buf) {
        if e.error_len().is_none() {
            end = e.valid_up_to(); // only an incomplete character at the end
        }
    }
    (
        String::from_utf8_lossy(&buf[..end]).to_string(),
        len > PREVIEW_BYTES,
        false,
    )
}

fn extract_embedded_preview(path: &Path) -> Option<String> {
    let ext = listing::extension(
        &path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
    );
    let zip_based = matches!(ext.as_str(), "kra" | "krz" | "ora");
    let render_based = matches!(
        ext.as_str(),
        "psd" | "psb" | "xcf" | "afphoto" | "afdesign" | "afpub" | "clip" | "pdn"
    );
    if !zip_based && !render_based {
        return None;
    }
    let dir = std::env::temp_dir().join("loaf-quicklook");
    let _ = fs::create_dir_all(&dir);
    let mtime = fs::metadata(path).ok().map(|m| m.mtime()).unwrap_or(0);
    let base = format!(
        "{}-{}",
        crate::pane::hex_path(&path.to_string_lossy()),
        mtime
    );
    let out = dir.join(format!("{}.png", base));
    if out.exists() {
        return Some(out.to_string_lossy().to_string());
    }

    if zip_based {
        for member in ["mergedimage.png", "preview.png"] {
            let member_owned = member.to_string();
            let path_str = path.to_string_lossy().to_string();
            let tools: Vec<(&str, Vec<String>)> = vec![
                ("unzip", vec!["-p".into(), path_str.clone(), member_owned.clone()]),
                ("7z", vec!["e".into(), "-so".into(), path_str.clone(), member_owned.clone()]),
                ("7za", vec!["e".into(), "-so".into(), path_str.clone(), member_owned.clone()]),
                ("bsdtar", vec!["-xOf".into(), path_str.clone(), member_owned.clone()]),
                ("python3", vec!["-c".into(), "import sys,zipfile\nz=zipfile.ZipFile(sys.argv[1])\nsys.stdout.buffer.write(z.read(sys.argv[2]))\n".into(), path_str.clone(), member_owned.clone()]),
            ];
            for (tool, args) in tools {
                let status = std::process::Command::new(tool)
                    .args(&args)
                    .stdout(std::process::Stdio::piped())
                    .stderr(std::process::Stdio::null())
                    .output();
                if let Ok(outp) = status {
                    if outp.status.success()
                        && !outp.stdout.is_empty()
                        && fs::write(&out, &outp.stdout).is_ok()
                    {
                        return Some(out.to_string_lossy().to_string());
                    }
                }
            }
        }
    }

    if render_based {
        let input = path.to_string_lossy().to_string();
        let output = out.to_string_lossy().to_string();
        let cmds: Vec<(String, Vec<String>)> = vec![
            (
                "magick".into(),
                vec![format!("{}[0]", input), "-flatten".into(), output.clone()],
            ),
            (
                "convert".into(),
                vec![format!("{}[0]", input), "-flatten".into(), output.clone()],
            ),
            (
                "ffmpeg".into(),
                vec![
                    "-y".into(),
                    "-i".into(),
                    input.clone(),
                    "-frames:v".into(),
                    "1".into(),
                    output.clone(),
                ],
            ),
        ];
        for (cmd, args) in cmds {
            let status = std::process::Command::new(&cmd)
                .args(&args)
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .status();
            if let Ok(st) = status {
                if st.success() && out.exists() {
                    return Some(out.to_string_lossy().to_string());
                }
            }
        }
    }
    None
}

fn read_audio_metadata(path: &Path) -> (String, String, String) {
    let mut out = None;
    for cmd in [
        "ffprobe",
        "/run/current-system/sw/bin/ffprobe",
        "/etc/profiles/per-user/m_uvex/bin/ffprobe",
    ] {
        if let Ok(o) = std::process::Command::new(cmd)
            .args(["-v", "quiet", "-print_format", "json", "-show_format"])
            .arg(path)
            .output()
        {
            if o.status.success() {
                out = Some(o);
                break;
            }
        }
    }
    let Some(out) = out else {
        return (String::new(), String::new(), String::new());
    };
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(&out.stdout) else {
        return (String::new(), String::new(), String::new());
    };
    let tags = &v["format"]["tags"];
    let get = |name: &str| -> String {
        if let Some(obj) = tags.as_object() {
            for (k, val) in obj {
                if k.eq_ignore_ascii_case(name) {
                    if let Some(s) = val.as_str() {
                        let t = s.trim();
                        if !t.is_empty() {
                            return t.to_string();
                        }
                    }
                }
            }
        }
        String::new()
    };
    (get("title"), get("artist"), get("album"))
}

pub fn document_page(path: &Path, page: u32, width: u32) -> String {
    let ext = listing::extension(
        &path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
    );
    let dir = std::env::temp_dir().join("loaf-doc-preview");
    let _ = fs::create_dir_all(&dir);
    let mtime = fs::metadata(path).ok().map(|m| m.mtime()).unwrap_or(0);
    let base = format!(
        "{}-{}-{}",
        crate::pane::hex_path(&path.to_string_lossy()),
        mtime,
        width
    );
    let out = dir.join(format!("{}-{}.png", base, page));
    if out.exists() {
        return out.to_string_lossy().to_string();
    }

    let lock = dir.join(format!("{}-{}.lock", base, page));
    if lock.exists() {
        return String::new();
    }
    let _ = fs::write(&lock, b"1");

    let path = path.to_path_buf();
    std::thread::spawn(move || {
        let out_prefix = dir.join(format!("{}-{}", base, page));
        let out_prefix_str = out_prefix.to_string_lossy().to_string();
        let path_str = path.to_string_lossy().to_string();
        let page_s = page.to_string();
        let width_s = width.max(320).to_string();
        if ext == "pdf" {
            let _ = std::process::Command::new("pdftoppm")
                .args([
                    "-png",
                    "-f",
                    &page_s,
                    "-l",
                    &page_s,
                    "-scale-to-x",
                    &width_s,
                    "-scale-to-y",
                    "-1",
                    &path_str,
                    &out_prefix_str,
                ])
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .status();
            if let Ok(rd) = fs::read_dir(&dir) {
                for e in rd.flatten() {
                    let name = e.file_name().to_string_lossy().to_string();
                    if name.starts_with(&format!("{}-", base)) && name.ends_with(".png") {
                        let stem = name.trim_end_matches(".png");
                        let num = stem.rsplit('-').next().unwrap_or("");
                        if num.parse::<u32>().ok() == Some(page) {
                            let _ = fs::rename(e.path(), &out);
                            break;
                        }
                    }
                }
            }
        }
        let _ = fs::remove_file(&lock);
    });
    String::new()
}

pub fn document_page_count(path: &Path) -> u32 {
    let ext = listing::extension(
        &path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
    );
    if ext == "pdf" {
        if let Ok(out) = std::process::Command::new("pdfinfo").arg(path).output() {
            if out.status.success() {
                let s = String::from_utf8_lossy(&out.stdout);
                for line in s.lines() {
                    if let Some(v) = line.strip_prefix("Pages:") {
                        return v.trim().parse::<u32>().unwrap_or(0);
                    }
                }
            }
        }
    }
    0
}

/// Turns the flat archive listing into a depth-first, dirs-first tree rows
/// suitable for the Quick Look archive browser. Also returns file/folder counts
/// and the total uncompressed size of *all* members, not just the rows shown.
fn build_archive_preview(
    entries: Vec<archive::Entry>,
) -> (Vec<QuickLookArchiveEntry>, u32, u32, String, bool) {
    let mut files = 0u32;
    let mut folders = 0u32;
    let mut total_size = 0u64;
    let mut children: std::collections::HashMap<String, Vec<archive::Entry>> =
        std::collections::HashMap::new();
    for e in entries {
        if e.is_dir {
            folders += 1;
        } else {
            files += 1;
            total_size = total_size.saturating_add(e.size);
        }
        let parent = match e.path.rsplit_once('/') {
            Some((p, _)) => p.to_string(),
            None => String::new(),
        };
        children.entry(parent).or_default().push(e);
    }
    for list in children.values_mut() {
        list.sort_by(|a, b| {
            let name = |e: &archive::Entry| {
                e.path
                    .rsplit('/')
                    .next()
                    .unwrap_or(&e.path)
                    .to_lowercase()
            };
            b.is_dir
                .cmp(&a.is_dir)
                .then_with(|| name(a).cmp(&name(b)))
                .then_with(|| a.path.cmp(&b.path))
        });
    }

    let mut rows = Vec::new();
    let mut stack: Vec<(Vec<archive::Entry>, usize, u32)> =
        vec![(children.remove("").unwrap_or_default(), 0, 0)];
    let mut truncated = false;
    while let Some((list, idx, depth)) = stack.last_mut() {
        if *idx >= list.len() {
            stack.pop();
            continue;
        }
        let e = list[*idx].clone();
        *idx += 1;
        let depth = *depth;
        if rows.len() >= ARCHIVE_PREVIEW_LIMIT {
            truncated = true;
            break;
        }
        let name = e.path.rsplit('/').next().unwrap_or(&e.path).to_string();
        let icon = listing::classify(&name, e.is_dir).0.to_string();
        if e.is_dir {
            let sub = children.remove(&e.path).unwrap_or_default();
            stack.push((sub, 0, depth + 1));
        }
        rows.push(QuickLookArchiveEntry {
            name,
            path: e.path,
            is_dir: e.is_dir,
            icon,
            size_str: if e.is_dir {
                String::new()
            } else {
                util::format_size(e.size)
            },
            modified: e.modified,
            depth,
        });
    }
    (
        rows,
        files,
        folders,
        util::format_size(total_size),
        truncated,
    )
}

pub fn quick_look(path: &Path) -> QuickLook {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let meta = fs::metadata(path).ok();
    let mut q = QuickLook {
        name: name.clone(),
        path: path.to_string_lossy().to_string(),
        kind: "none".into(),
        note: Message::key(MessageKey::InfoNoPreview).to_string(),
        ..Default::default()
    };
    let Some(meta) = meta else {
        q.note = Message::key(MessageKey::InfoMissing).to_string();
        return q;
    };
    q.modified = meta.mtime();
    if meta.is_dir() {
        q.kind = "folder".into();
        let mut items: Vec<QuickLookEntry> = Vec::new();
        if let Ok(rd) = fs::read_dir(path) {
            for e in rd.flatten() {
                let p = e.path();
                let name = e.file_name().to_string_lossy().to_string();
                let md = fs::symlink_metadata(&p).ok();
                let is_dir = md.as_ref().map(|m| m.is_dir()).unwrap_or(false);
                let (icon, _, _, thumbable) = listing::classify(&name, is_dir);
                let mut image_url = String::new();
                let mut thumb_id = String::new();
                let ext = listing::extension(&name);
                if !is_dir && (listing::is_image_ext(&ext) || thumbable) {
                    let mtime = md.as_ref().map(|m| m.mtime()).unwrap_or(0);
                    let id = format!("{}-{}", crate::pane::hex_path(&p.to_string_lossy()), mtime);
                    if listing::is_image_ext(&ext) {
                        image_url = format!("file://{}", crate::trash::encode_path(&p));
                    }
                    thumb_id = id;
                }
                items.push(QuickLookEntry {
                    name,
                    path: p.to_string_lossy().to_string(),
                    is_dir,
                    icon: icon.to_string(),
                    thumb_id,
                    image_url,
                });
            }
        }
        items.sort_by(|a, b| {
            b.is_dir
                .cmp(&a.is_dir)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        let total = items.len();
        if total > 600 {
            items.truncate(600);
            q.truncated = true;
        }
        q.note = Message::key(MessageKey::InfoFolderItems)
            .count(total)
            .to_string();
        q.entries = items;
        return q;
    }
    q.size_str = util::format_size(meta.len());
    q.mime = native::mime_type(path, true);
    let ext = listing::extension(&name);
    let is_gif = ext == "gif" || q.mime == "image/gif";
    if is_gif {
        q.kind = "gif".into();
        q.media_url = format!("file://{}", crate::trash::encode_path(path));
        q.image_url = q.media_url.clone();
        q.note.clear();
        return q;
    }
    if listing::is_image_ext(&ext) || q.mime.starts_with("image/") {
        q.kind = "image".into();
        if let Some(preview) = extract_embedded_preview(path) {
            q.image_url = format!("file://{}", crate::trash::encode_path(Path::new(&preview)));
        } else {
            q.image_url = format!("file://{}", crate::trash::encode_path(path));
        }
        // Formats Qt can't decode fall back to a large generated thumbnail.
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.note.clear();
        return q;
    }
    if archive::is_archive(path) {
        q.kind = "archive".into();
        let mut result = archive::list(path, "");
        if matches!(result, Err(archive::ArchiveError::NeedPassword)) {
            let pass = crate::core::secret_get(&format!("archive:{}", path.to_string_lossy()));
            if !pass.is_empty() {
                result = archive::list(path, &pass);
            }
        }
        match result {
            Ok(entries) => {
                let (rows, files, folders, size_str, truncated) = build_archive_preview(entries);
                q.archive_entries = rows;
                q.archive_file_count = files;
                q.archive_folder_count = folders;
                q.archive_size_str = size_str;
                q.truncated = truncated;
                q.note.clear();
            }
            Err(archive::ArchiveError::NeedPassword) => {
                q.archive_encrypted = true;
                q.note = Message::key(MessageKey::InfoEncryptedArchive).to_string();
            }
            Err(e) => q.note = e.to_string(),
        }
        return q;
    }
    let is_document = matches!(ext.as_str(), "pdf" | "epub");
    if is_document {
        q.kind = "document".into();
        q.page_count = document_page_count(path);
        q.note.clear();
        return q;
    }
    let is_video = listing::is_video_ext(&ext) || q.mime.starts_with("video/");
    if is_video {
        q.kind = "video".into();
        q.media_url = format!("file://{}", crate::trash::encode_path(path));
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.note.clear();
        return q;
    }
    let is_audio = listing::is_audio_ext(&ext) || q.mime.starts_with("audio/");
    if is_audio {
        q.kind = "audio".into();
        q.media_url = format!("file://{}", crate::trash::encode_path(path));
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        let (title, artist, album) = read_audio_metadata(path);
        q.title = title;
        q.artist = artist;
        q.album = album;
        q.note.clear();
        return q;
    }
    let (_, _, _, thumbable) = listing::classify(&name, false);
    if thumbable {
        q.kind = "thumbnail".into();
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.note = Message::key(MessageKey::InfoPressEnter).to_string();
        return q;
    }
    let (text, truncated, binary) = read_head(path);
    if binary {
        q.note = Message::key(MessageKey::InfoBinaryFile).to_string();
        return q;
    }
    q.kind = "text".into();
    q.language = preview_language_name(&name, &ext).into();
    q.text = text;
    q.truncated = truncated;
    q.note.clear();
    q
}
fn user_name(uid: u32) -> String {
    let mut buf = vec![0i8; 4096];
    let mut pw: libc::passwd = unsafe { std::mem::zeroed() };
    let mut out: *mut libc::passwd = std::ptr::null_mut();
    let rc = unsafe {
        libc::getpwuid_r(
            uid,
            &mut pw,
            buf.as_mut_ptr() as *mut libc::c_char,
            buf.len(),
            &mut out,
        )
    };
    if rc == 0 && !out.is_null() {
        return unsafe { std::ffi::CStr::from_ptr(pw.pw_name) }
            .to_string_lossy()
            .to_string();
    }
    uid.to_string()
}

fn group_name(gid: u32) -> String {
    let mut buf = vec![0i8; 4096];
    let mut gr: libc::group = unsafe { std::mem::zeroed() };
    let mut out: *mut libc::group = std::ptr::null_mut();
    let rc = unsafe {
        libc::getgrgid_r(
            gid,
            &mut gr,
            buf.as_mut_ptr() as *mut libc::c_char,
            buf.len(),
            &mut out,
        )
    };
    if rc == 0 && !out.is_null() {
        return unsafe { std::ffi::CStr::from_ptr(gr.gr_name) }
            .to_string_lossy()
            .to_string();
    }
    gid.to_string()
}

pub fn mode_string(mode: u32, is_dir: bool, is_link: bool) -> String {
    let mut s = String::with_capacity(10);
    s.push(if is_link {
        'l'
    } else if is_dir {
        'd'
    } else {
        '-'
    });
    for shift in [6, 3, 0] {
        let bits = (mode >> shift) & 7;
        s.push(if bits & 4 != 0 { 'r' } else { '-' });
        s.push(if bits & 2 != 0 { 'w' } else { '-' });
        s.push(if bits & 1 != 0 { 'x' } else { '-' });
    }
    s
}

/// The mount that holds `path`: (mount point, filesystem type, device).
pub(crate) fn mount_of(path: &Path) -> Option<(String, String, String)> {
    let path = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let mounts = fs::read_to_string("/proc/self/mounts").ok()?;
    let mut best: Option<(String, String, String)> = None;
    for line in mounts.lines() {
        let mut f = line.split_whitespace();
        let (Some(dev), Some(mp), Some(fs_type)) = (f.next(), f.next(), f.next()) else {
            continue;
        };
        let mp = crate::trash::unescape_mount(mp);
        if path.starts_with(&mp) && best.as_ref().is_none_or(|b| mp.len() >= b.0.len()) {
            best = Some((mp, fs_type.to_string(), crate::trash::unescape_mount(dev)));
        }
    }
    best
}

fn access_ok(path: &Path, mode: libc::c_int) -> bool {
    let Ok(c) = std::ffi::CString::new(path.as_os_str().as_encoded_bytes()) else {
        return false;
    };
    unsafe { libc::access(c.as_ptr(), mode) == 0 }
}

pub fn item_info(path: &Path) -> serde_json::Value {
    let lmeta = fs::symlink_metadata(path);
    let Ok(lmeta) = lmeta else {
        return serde_json::json!({ "name": path.file_name().map(|n| n.to_string_lossy().to_string()), "path": path, "exists": false });
    };
    let is_link = lmeta.file_type().is_symlink();
    let meta = if is_link {
        fs::metadata(path).unwrap_or(lmeta.clone())
    } else {
        lmeta.clone()
    };
    let is_dir = meta.is_dir();
    let mime = if is_dir {
        "inode/directory".to_string()
    } else {
        native::mime_type(path, true)
    };
    let created = "-".to_string();
    let free = path
        .parent()
        .and_then(|p| crate::drives::statvfs(&p.to_string_lossy()))
        .map(|(_, f)| util::format_size(f))
        .unwrap_or_else(|| "-".into());
    let mode = meta.permissions().mode() & 0o7777;
    let mount = mount_of(path);
    let entry = listing::entries_for_paths(&[path.to_path_buf()])
        .into_iter()
        .next();
    let custom_icon = crate::custom_icons::get(&path.to_string_lossy()).unwrap_or_default();
    let thumb_id = if !custom_icon.is_empty() {
        format!("{}-0", crate::pane::hex_path(&custom_icon))
    } else if entry.as_ref().is_some_and(|e| e.thumbable) {
        format!(
            "{}-{}",
            crate::pane::hex_path(&path.to_string_lossy()),
            meta.mtime()
        )
    } else {
        String::new()
    };
    let usage = path
        .parent()
        .and_then(|p| crate::drives::statvfs(&p.to_string_lossy()));
    let total = usage.map(|(t, _)| util::format_size(t)).unwrap_or_default();
    let used_fraction = usage
        .filter(|(t, _)| *t > 0)
        .map(|(t, f)| (t - f) as f64 / t as f64)
        .unwrap_or(0.0);
    let mut value = serde_json::json!({
        "exists": true,
        "name": path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_else(|| "/".into()),
        "path": path.to_string_lossy(),
        "parent": path.parent().map(|p| p.to_string_lossy().to_string()).unwrap_or_default(),
        "is_dir": is_dir,
        "is_symlink": is_link,
        "link_target": if is_link { fs::read_link(path).map(|t| t.to_string_lossy().to_string()).unwrap_or_default() } else { String::new() },
        "size": if is_dir { 0 } else { meta.len() },
        "size_str": if is_dir { "-".to_string() } else { format!("{} ({} bytes)", util::format_size(meta.len()), meta.len()) },
        "items": if is_dir { fs::read_dir(path).map(|r| r.count()).unwrap_or(0) } else { 0 },
        "modified_ts": meta.mtime(),
        "accessed_ts": meta.atime(),
        "created_ts": meta.created().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs() as i64).unwrap_or(0),
        "mime": mime,
        "type": if is_dir { "Folder".to_string() } else { native::mime_comment(&mime) },
        "modified": String::new(),
        "accessed": String::new(),
        "created": created,
        "mode": format!("{:o}", mode),
        "mode_bits": mode,
        "mode_str": mode_string(mode, is_dir, is_link),
        "owner": user_name(meta.uid()),
        "group": group_name(meta.gid()),
        "is_owner": meta.uid() == unsafe { libc::getuid() },
        "free_space": free,
    });
    let extra = serde_json::json!({
        "size_on_disk": if is_dir { 0 } else { meta.blocks() * 512 },
        "size_on_disk_str": if is_dir { "-".to_string() } else { util::format_size(meta.blocks() * 512) },
        "inode": meta.ino(),
        "hard_links": meta.nlink(),
        "extension": if is_dir { String::new() } else { listing::extension(&path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default()) },
        "is_hidden": path.file_name().map(|n| n.to_string_lossy().starts_with('.')).unwrap_or(false),
        "readable": access_ok(path, libc::R_OK),
        "writable": access_ok(path, libc::W_OK),
        "mount_point": mount.as_ref().map(|m| m.0.clone()).unwrap_or_default(),
        "fs_type": mount.as_ref().map(|m| m.1.clone()).unwrap_or_default(),
        "device": mount.as_ref().map(|m| m.2.clone()).unwrap_or_default(),
        "total_space": total,
        "used_fraction": used_fraction,
        "disk_usage_supported": !is_link && is_dir && crate::disk_usage::is_supported_target(path),
        "custom_icon": custom_icon,
        "custom_icon_spec": crate::custom_icons::spec(&path.to_string_lossy()).unwrap_or_default(),
        "icon": entry.as_ref().map(|e| e.icon).unwrap_or(if is_dir { "folder" } else { "file" }),
        "system_icon": entry.as_ref().map(|e| e.system_icon).unwrap_or(""),
        "thumb_id": thumb_id,
    });
    if let (Some(obj), serde_json::Value::Object(extra)) = (value.as_object_mut(), extra) {
        obj.extend(extra);
    }
    value
}

/// Applies `mode` to `path` (and below, if `recursive`). Files never gain
/// execute bits they didn't have; folders get the mode as given.
pub fn set_permissions(path: &Path, mode: u32, recursive: bool) -> std::io::Result<()> {
    let apply = |p: &Path, is_dir: bool| -> std::io::Result<()> {
        let cur = fs::symlink_metadata(p)?.permissions().mode();
        let new = if is_dir || !recursive {
            mode
        } else {
            (mode & !0o111) | (cur & 0o111 & mode)
        };
        fs::set_permissions(p, fs::Permissions::from_mode(new & 0o7777))
    };
    let meta = fs::symlink_metadata(path)?;
    if meta.file_type().is_symlink() {
        return Ok(()); // permissions of links are meaningless on Linux
    }
    apply(path, meta.is_dir())?;
    if recursive && meta.is_dir() {
        let mut stack = vec![path.to_path_buf()];
        while let Some(d) = stack.pop() {
            for e in fs::read_dir(&d)?.flatten() {
                let Ok(ft) = e.file_type() else { continue };
                if ft.is_symlink() {
                    continue;
                }
                apply(&e.path(), ft.is_dir())?;
                if ft.is_dir() {
                    stack.push(e.path());
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn modes() {
        assert_eq!(mode_string(0o755, true, false), "drwxr-xr-x");
        assert_eq!(mode_string(0o640, false, false), "-rw-r-----");
    }

    #[test]
    fn head_is_bounded() {
        let p = std::env::temp_dir().join(format!("loaf-info-{}.txt", std::process::id()));
        fs::write(&p, "é".repeat(200_000)).unwrap();
        let (text, truncated, binary) = read_head(&p);
        assert!(truncated && !binary);
        assert!(text.len() <= PREVIEW_BYTES as usize);
        assert!(!text.contains('\u{fffd}'), "no broken character at the cut");
        fs::remove_file(&p).unwrap();
    }

    #[test]
    fn recursive_permissions_keep_file_exec_bits() {
        let d = std::env::temp_dir().join(format!("loaf-perm-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("sub")).unwrap();
        fs::write(d.join("sub/a.txt"), b"").unwrap();
        fs::write(d.join("sub/run.sh"), b"").unwrap();
        fs::set_permissions(d.join("sub/run.sh"), fs::Permissions::from_mode(0o755)).unwrap();
        set_permissions(&d, 0o750, true).unwrap();
        let m = |p: &str| fs::metadata(d.join(p)).unwrap().permissions().mode() & 0o777;
        assert_eq!(m("sub"), 0o750);
        assert_eq!(m("sub/a.txt"), 0o640);
        assert_eq!(m("sub/run.sh"), 0o750);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn archive_preview_is_a_depth_first_tree() {
        let entry = |path: &str, is_dir: bool, size: u64| archive::Entry {
            path: path.into(),
            is_dir,
            size,
            modified: String::new(),
        };
        let rows = build_archive_preview(archive::with_implied_dirs(vec![
            entry("b.txt", false, 12),
            entry("alpha/sub/data.bin", false, 100),
            entry("alpha/README.md", false, 4),
        ]));
        assert_eq!(rows.1, 3, "file count");
        assert_eq!(rows.2, 2, "folder count (including implied)");
        assert_eq!(rows.3, util::format_size(116));
        assert!(!rows.4, "small archive is not truncated");
        let outline: Vec<(String, u32, bool)> = rows
            .0
            .iter()
            .map(|r| (r.name.clone(), r.depth, r.is_dir))
            .collect();
        assert_eq!(
            outline,
            vec![
                ("alpha".into(), 0, true),
                ("sub".into(), 1, true),
                ("data.bin".into(), 2, false),
                ("README.md".into(), 1, false),
                ("b.txt".into(), 0, false),
            ]
        );
        assert_eq!(rows.0[3].icon, "file-text");
        assert_eq!(rows.0[4].size_str, util::format_size(12));
    }

    #[test]
    fn quick_look_archive_has_tree_and_counts() {
        if crate::util::which_any(&["7z", "7zz", "7za", "zip"]).is_none() {
            return;
        }
        let d = std::env::temp_dir().join(format!("loaf-ql-arch-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("proj/src")).unwrap();
        fs::write(d.join("proj/src/main.rs"), b"fn main(){}").unwrap();
        let arch = d.join("sample.zip");
        crate::archive::compress(&arch, &[d.join("proj")], "zip", "", &|| false).unwrap();
        let q = quick_look(&arch);
        assert_eq!(q.kind, "archive");
        assert_eq!(q.archive_file_count, 1);
        assert_eq!(q.archive_folder_count, 2);
        assert!(q.archive_entries.iter().any(|e| e.path == "proj/src/main.rs" && e.depth == 2),
            "{:?}", q.archive_entries);
        assert!(q.note.is_empty());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn archive_preview_caps_rows() {
        let rows = build_archive_preview(
            (0..ARCHIVE_PREVIEW_LIMIT + 25)
                .map(|i| archive::Entry {
                    path: format!("f{:04}.txt", i),
                    is_dir: false,
                    size: 1,
                    modified: String::new(),
                })
                .collect(),
        );
        assert_eq!(rows.0.len(), ARCHIVE_PREVIEW_LIMIT);
        assert!(rows.4);
        assert_eq!(rows.1, (ARCHIVE_PREVIEW_LIMIT + 25) as u32, "counts cover all");
    }
}
