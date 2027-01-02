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

#[derive(Serialize, Default)]
pub struct QuickLookEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub icon: String,
    pub thumb_id: String,
    pub image_url: String,
    /// Inside an archive: the folder it is in ("" at the top) and its size.
    pub dir: String,
    pub size_str: String,
}

#[derive(Serialize, Default)]
pub struct QuickLook {
    pub name: String,
    pub path: String,
    /// image | gif | video | audio | text | office | epub | media | thumbnail | archive | folder | none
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
    pub loaf: crate::palette::LoafView,
}

pub fn preview_language_name(name: &str, ext: &str) -> &'static str {
    let lower = name.to_ascii_lowercase();
    let by_name = match lower.as_str() {
        "cmakelists.txt" => Some("cmake"),
        "dockerfile" | "containerfile" => Some("dockerfile"),
        "makefile" | "gnumakefile" | "bsdmakefile" | "justfile" => Some("make"),
        "meson.build" | "meson_options.txt" | "build" | "build.bazel" | "workspace"
        | "sconstruct" | "sconscript" | "pipfile" => Some("python"),
        "rakefile" | "gemfile" | "vagrantfile" | "podfile" | "brewfile" => Some("ruby"),
        "cargo.lock" | "poetry.lock" => Some("toml"),
        "flake.lock" | ".eslintrc" | ".prettierrc" | ".babelrc" | ".swcrc" => Some("json"),
        ".clang-format" | ".clang-tidy" | ".yamllint" => Some("yaml"),
        ".gitignore" | ".gitattributes" | ".gitmodules" | ".dockerignore" | ".editorconfig"
        | ".npmrc" | ".yarnrc" | ".gitconfig" | ".qmlformat.ini" | ".qmllint.ini" => Some("ini"),
        ".bashrc" | ".zshrc" | ".bash_profile" | ".bash_logout" | ".profile" | ".zprofile"
        | ".zshenv" | ".zlogin" | ".env" | ".env.local" | ".env.example" | ".envrc"
        | "pkgbuild" => Some("shell"),
        _ if lower.starts_with("dockerfile.") || lower.starts_with("containerfile.") => {
            Some("dockerfile")
        }
        _ if lower.starts_with(".env.") => Some("shell"),
        _ => None,
    };
    if let Some(lang) = by_name {
        return lang;
    }
    preview_language(ext)
}

pub fn preview_language(ext: &str) -> &'static str {
    match ext.to_ascii_lowercase().as_str() {
        "md" | "markdown" | "mdown" | "mkd" | "mkdn" | "mdwn" | "mdx" | "rmd" | "qmd" => "markdown",
        "rs" => "rust",
        "py" | "pyw" | "pyi" | "pyx" | "bzl" | "star" | "gd" => "python",
        "js" | "mjs" | "cjs" | "jsx" => "javascript",
        "ts" | "mts" | "cts" | "tsx" => "typescript",
        "c" | "h" => "c",
        "cpp" | "cc" | "cxx" | "c++" | "hpp" | "hh" | "hxx" | "h++" | "inl" | "ipp" | "cu"
        | "cuh" => "cpp",
        "java" | "groovy" | "gradle" => "java",
        "kt" | "kts" => "kotlin",
        "swift" => "swift",
        "cs" | "csx" => "csharp",
        "go" => "go",
        "zig" | "zon" => "zig",
        "sh" | "bash" | "zsh" | "ksh" | "csh" | "fish" | "nu" | "ps1" | "psm1" | "bat" | "cmd"
        | "awk" => "shell",
        "nix" => "nix",
        "lua" | "luau" => "lua",
        "sql" | "psql" | "ddl" | "dml" => "sql",
        "pl" | "pm" | "t" => "perl",
        "rb" | "rake" | "gemspec" => "ruby",
        "php" | "phtml" => "php",
        "hs" | "lhs" => "haskell",
        "ex" | "exs" => "elixir",
        "cmake" => "cmake",
        "mk" | "mak" | "make" => "make",
        "asm" | "s" | "nasm" => "asm",
        "diff" | "patch" => "diff",
        "glsl" | "vert" | "frag" | "geom" | "comp" | "tesc" | "tese" | "wgsl" | "hlsl"
        | "slang" => "glsl",
        "html" | "htm" | "xml" | "svg" | "qml" | "xhtml" | "vue" | "svelte" | "astro" | "plist"
        | "ui" | "qrc" | "csproj" | "vbproj" | "xsl" | "xslt" | "xsd" | "rss" | "atom" => "markup",
        "css" | "scss" | "sass" | "less" | "styl" => "css",
        "json" | "json5" | "jsonc" | "geojson" | "webmanifest" => "json",
        "yaml" | "yml" => "yaml",
        "toml" => "toml",
        "ini" | "conf" | "cfg" | "properties" | "env" | "desktop" | "service" | "socket"
        | "timer" | "mount" | "target" | "portal" => "ini",
        "scala" | "ml" | "mli" | "erl" | "hrl" | "clj" | "cljs" | "cljc" | "dart" | "r" | "jl"
        | "fs" | "fsi" | "fsx" | "nim" | "cr" | "v" | "d" | "elm" | "purs" | "sol" | "proto"
        | "graphql" | "gql" | "tf" | "tfvars" | "hcl" | "prisma" | "meson" => "c_like",
        _ => "text",
    }
}

/// Detects code language from filename, extension, and file head content
/// (handling shebangs and Qt Linguist `.ts` XML files).
pub fn detect_language_from_content(name: &str, ext: &str, text: &str) -> &'static str {
    if ext.eq_ignore_ascii_case("ts") {
        let trimmed = text.trim_start_matches('\u{feff}').trim_start();
        if trimmed.starts_with("<?xml")
            || trimmed.starts_with("<!DOCTYPE TS")
            || trimmed.starts_with("<TS")
        {
            return "markup";
        }
    }
    let detected = preview_language_name(name, ext);
    if detected != "text" {
        return detected;
    }
    if let Some(first) = text.lines().next().and_then(|l| l.strip_prefix("#!")) {
        let mut parts = first.split_whitespace();
        let interp = match parts.next() {
            Some(cmd) if cmd.ends_with("/env") || cmd == "env" => {
                parts.find(|a| !a.starts_with('-')).unwrap_or("")
            }
            Some(cmd) => cmd.rsplit('/').next().unwrap_or(cmd),
            None => "",
        };
        let interp = interp.to_ascii_lowercase();
        if interp.starts_with("python") {
            return "python";
        }
        if matches!(
            interp.as_str(),
            "sh" | "bash" | "zsh" | "dash" | "fish" | "ksh" | "ash" | "nu" | "nushell"
        ) {
            return "shell";
        }
        if matches!(interp.as_str(), "node" | "nodejs" | "deno" | "bun") {
            return "javascript";
        }
        if interp.starts_with("ruby") {
            return "ruby";
        }
        if interp.starts_with("perl") {
            return "perl";
        }
        if interp.starts_with("lua") {
            return "lua";
        }
        if interp.starts_with("php") {
            return "php";
        }
        if interp == "elixir" {
            return "elixir";
        }
    }
    "text"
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
    let dir = crate::util::cache_home().join("loaf").join("quicklook");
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
    let dir = crate::util::cache_home().join("loaf").join("doc-preview");
    let _ = fs::create_dir_all(&dir);
    // Nanoseconds: a file saved twice in one second still gets fresh pages.
    let mtime = fs::metadata(path)
        .map(|m| m.mtime() * 1_000_000_000 + m.mtime_nsec())
        .unwrap_or(0);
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
    // A lock left behind by a crash stops counting after half a minute.
    let busy = fs::metadata(&lock)
        .and_then(|m| m.modified())
        .is_ok_and(|t| t.elapsed().is_ok_and(|e| e.as_secs() < 30));
    if busy {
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
                    "-cropbox",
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

/// Size of every PDF page as shown, in points.
pub fn document_page_sizes(path: &Path) -> Vec<[f64; 2]> {
    let mut cmd = std::process::Command::new("pdfinfo");
    cmd.args(["-f", "1", "-l", "1000000"]).arg(path);
    let (_, out, _) = crate::util::run_capture(cmd, None);
    crate::pdfedit::parse_page_sizes(&out)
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
                    ..Default::default()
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
        match archive::list(path, "") {
            Ok(entries) => {
                let total = entries.iter().filter(|e| !e.is_dir).count();
                q.truncated = entries.len() > ARCHIVE_ENTRIES;
                q.entries = archive_entries(path, entries);
                q.note = Message::key(MessageKey::InfoArchiveFiles)
                    .count(total)
                    .to_string();
            }
            Err(archive::ArchiveError::NeedPassword) => {
                q.note = Message::key(MessageKey::InfoEncryptedArchive).to_string()
            }
            Err(e) => q.note = e.to_string(),
        }
        return q;
    }
    if ext == "epub" {
        q.kind = "epub".into();
        q.note.clear();
        return q;
    }
    if ext == "pdf" {
        q.kind = "document".into();
        q.page_count = document_page_count(path);
        q.note.clear();
        return q;
    }
    if crate::office::supported(path) {
        q.kind = "office".into();
        q.note.clear();
        return q;
    }
    if ext == "loaf" {
        q.kind = "loaf".into();
        q.loaf = crate::palette::view_file(path);
        q.note.clear();
        return q;
    }
    // MIME detection goes by the name, so it calls TypeScript a video.
    let is_video = listing::is_video_file(path)
        || (q.mime.starts_with("video/") && !matches!(ext.as_str(), "ts" | "mts"));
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
    q.language = detect_language_from_content(&name, &ext, &text).into();
    q.text = text;
    q.truncated = truncated;
    q.note.clear();
    q
}

/// How much of an archive Quick Look lists.
const ARCHIVE_ENTRIES: usize = 5000;

/// Everything inside an archive, folders first, each with the folder it is in
/// so Quick Look can go through it one level at a time.
fn archive_entries(file: &Path, mut entries: Vec<archive::Entry>) -> Vec<QuickLookEntry> {
    entries.sort_by_cached_key(|e| (!e.is_dir, e.path.to_lowercase()));
    entries
        .into_iter()
        .take(ARCHIVE_ENTRIES)
        .map(|e| {
            let (dir, name) = e.path.rsplit_once('/').unwrap_or(("", &e.path));
            QuickLookEntry {
                name: name.to_string(),
                path: format!(
                    "{}{}#{}",
                    crate::pane::ARCHIVE_SCHEME,
                    file.to_string_lossy(),
                    e.path
                ),
                is_dir: e.is_dir,
                icon: listing::classify(name, e.is_dir).0.to_string(),
                dir: dir.to_string(),
                size_str: if e.is_dir {
                    String::new()
                } else {
                    util::format_size(e.size)
                },
                ..Default::default()
            }
        })
        .collect()
}

/// Preview of a file inside an archive, unpacked into `target` first.
pub fn quick_look_member(url: &str, target: &Path, password: &str) -> QuickLook {
    let rest = url.strip_prefix(crate::pane::ARCHIVE_SCHEME).unwrap_or(url);
    let (file, member) = crate::pane::split_archive_url(rest);
    let unpacked = target.join(&member);
    let inside = !member.is_empty() && !member.split('/').any(|part| part == "..");
    let found = if inside && unpacked.exists() {
        Ok(unpacked)
    } else {
        archive::extract_member(&file, &member, target, password)
    };
    match found {
        Ok(path) => quick_look(&path),
        Err(e) => QuickLook {
            name: member.rsplit('/').next().unwrap_or("").to_string(),
            path: url.to_string(),
            kind: "none".into(),
            note: match e {
                archive::ArchiveError::NeedPassword => {
                    Message::key(MessageKey::InfoEncryptedArchive).to_string()
                }
                e => e.to_string(),
            },
            ..Default::default()
        },
    }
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

pub fn probe_path(path: &Path) -> serde_json::Value {
    let Ok(lmeta) = fs::symlink_metadata(path) else {
        return serde_json::json!({
            "exists": false,
            "is_dir": false,
            "parent": path.parent().map(|p| p.to_string_lossy().to_string()).unwrap_or_default(),
        });
    };
    let meta = if lmeta.file_type().is_symlink() {
        fs::metadata(path).unwrap_or(lmeta)
    } else {
        lmeta
    };
    serde_json::json!({
        "exists": true,
        "is_dir": meta.is_dir(),
        "parent": path.parent().map(|p| p.to_string_lossy().to_string()).unwrap_or_default(),
    })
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
    fn archives_open_level_by_level() {
        let d = std::env::temp_dir().join(format!("loaf-look-zip-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        let zip = d.join("a.zip");
        fs::write(
            &zip,
            crate::epub::tests::stored_zip(&[("notes.txt", "hello"), ("docs/in/x.md", "# Hi")]),
        )
        .unwrap();
        let look = quick_look(&zip);
        assert_eq!(look.kind, "archive");
        let level = |dir: &str| -> Vec<&str> {
            let inside = look.entries.iter().filter(|e| e.dir == dir);
            inside.map(|e| e.name.as_str()).collect()
        };
        assert_eq!(level(""), ["docs", "notes.txt"]);
        assert_eq!(level("docs"), ["in"]);
        assert_eq!(level("docs/in"), ["x.md"]);

        let url = &look.entries.iter().find(|e| e.name == "x.md").unwrap().path;
        let member = quick_look_member(url, &d.join("out"), "");
        assert_eq!(
            (member.kind.as_str(), member.text.as_str()),
            ("text", "# Hi")
        );
        let bad = format!("archive://{}#../a.zip", zip.display());
        assert_eq!(quick_look_member(&bad, &d.join("out"), "").kind, "none");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn probe_path_handles_files_dirs_symlinks_and_missing() {
        let root = std::env::temp_dir().join(format!("loaf-probe-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let dir = root.join("sub");
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("note.txt");
        fs::write(&file, b"hi").unwrap();
        let link = root.join("sub-link");
        std::os::unix::fs::symlink(&dir, &link).unwrap();
        let broken = root.join("broken-link");
        std::os::unix::fs::symlink(root.join("does-not-exist"), &broken).unwrap();

        let p_dir = probe_path(&dir);
        assert_eq!(p_dir["exists"], true);
        assert_eq!(p_dir["is_dir"], true);
        assert_eq!(p_dir["parent"], root.to_string_lossy().as_ref());

        let p_file = probe_path(&file);
        assert_eq!(p_file["exists"], true);
        assert_eq!(p_file["is_dir"], false);
        assert_eq!(p_file["parent"], dir.to_string_lossy().as_ref());

        let p_link = probe_path(&link);
        assert_eq!(p_link["exists"], true);
        assert_eq!(p_link["is_dir"], true);

        let p_broken = probe_path(&broken);
        assert_eq!(p_broken["exists"], true);
        assert_eq!(p_broken["is_dir"], false);

        let p_missing = probe_path(&root.join("missing"));
        assert_eq!(p_missing["exists"], false);
        assert_eq!(p_missing["is_dir"], false);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn language_detection_covers_build_files_shebangs_and_qt_ts() {
        assert_eq!(preview_language_name("CMakeLists.txt", "txt"), "cmake");
        assert_eq!(preview_language_name("Dockerfile.dev", "dev"), "dockerfile");
        assert_eq!(preview_language_name("Makefile", ""), "make");
        assert_eq!(preview_language_name(".clang-format", ""), "yaml");
        assert_eq!(
            detect_language_from_content("script", "", "#!/usr/bin/env python3\nprint(1)\n"),
            "python"
        );
        assert_eq!(
            detect_language_from_content("run", "", "#!/bin/bash\necho hi\n"),
            "shell"
        );
        assert_eq!(
            detect_language_from_content(
                "loaf_en.ts",
                "ts",
                "<?xml version=\"1.0\"?><TS version=\"2.1\"></TS>"
            ),
            "markup"
        );
        assert_eq!(
            detect_language_from_content("app.ts", "ts", "export const x: number = 1;\n"),
            "typescript"
        );
    }
}
