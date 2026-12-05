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
pub struct QuickLook {
    pub name: String,
    pub path: String,
    /// image | text | media | video | pdf | thumbnail | archive | folder | git | excalidraw | none
    pub kind: String,
    pub language: String,
    pub text: String,
    pub truncated: bool,
    pub image_url: String,
    pub media_url: String,
    pub duration: f64,
    pub page_count: i32,
    pub tags: String,
    /// For "thumbnail" kind: id for image://thumb/ (video, pdf, font...).
    pub thumb_id: String,
    pub size_str: String,
    pub modified: i64,
    pub mime: String,
    pub note: String,
}

pub fn preview_language(ext: &str) -> &'static str {
    match ext {
        "md" | "markdown" => "markdown",
        "rs" => "rust",
        "py" | "pyw" => "python",
        "js" | "mjs" | "cjs" | "ts" | "jsx" | "tsx" => "javascript",
        "c" | "h" => "c",
        "cpp" | "cc" | "cxx" | "hpp" | "hh" => "cpp",
        "java" | "kt" | "kts" | "scala" => "java",
        "go" => "go",
        "sh" | "bash" | "zsh" | "fish" | "nu" | "ps1" | "bat" | "cmd" => "shell",
        "nix" => "nix",
        "lua" => "lua",
        "sql" => "sql",
        "html" | "htm" | "xml" | "svg" | "qml" | "xhtml" => "markup",
        "css" | "scss" | "sass" | "less" => "css",
        "json" | "json5" | "jsonc" => "json",
        "yaml" | "yml" | "toml" | "ini" | "conf" | "cfg" | "properties" => "yaml",
        "rb" | "php" | "swift" | "hs" | "ml" | "ex" | "exs" | "erl" | "clj" | "zig" | "dart"
        | "r" | "jl" => "c_like",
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

fn git_text(path: &Path, args: &[&str]) -> String {
    std::process::Command::new("git")
        .arg("-C")
        .arg(path)
        .args(args)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Not available".to_string())
}

fn pdf_page_count(path: &Path) -> i32 {
    std::process::Command::new("pdfinfo")
        .arg(path)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| {
            String::from_utf8_lossy(&o.stdout).lines().find_map(|line| {
                line.strip_prefix("Pages:")
                    .and_then(|v| v.trim().parse().ok())
            })
        })
        .unwrap_or(0)
}

fn media_duration(path: &Path) -> f64 {
    std::process::Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
        ])
        .arg(path)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8_lossy(&o.stdout).trim().parse().ok())
        .unwrap_or(0.0)
}

fn format_duration(seconds: f64) -> String {
    let total = seconds.max(0.0).round() as u64;
    let hours = total / 3600;
    let minutes = (total % 3600) / 60;
    let secs = total % 60;
    if hours > 0 {
        format!("{hours}:{minutes:02}:{secs:02}")
    } else {
        format!("{minutes}:{secs:02}")
    }
}

fn media_tags(path: &Path) -> String {
    std::process::Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format_tags=title,artist,album,album_artist,genre,date",
            "-of",
            "default=noprint_wrappers=1",
        ])
        .arg(path)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| {
            String::from_utf8_lossy(&o.stdout)
                .lines()
                .filter(|line| !line.trim().is_empty())
                .take(8)
                .collect::<Vec<_>>()
                .join("\n")
        })
        .unwrap_or_default()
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
        if path.join(".git").exists()
            || fs::read_to_string(path.join(".git")).is_ok_and(|t| t.starts_with("gitdir:"))
        {
            q.kind = "git".into();
            let branch = git_text(path, &["branch", "--show-current"]);
            let remotes = git_text(path, &["remote", "-v"]);
            let status = git_text(path, &["status", "--short", "--branch"]);
            let history = git_text(
                path,
                &[
                    "log",
                    "-20",
                    "--graph",
                    "--date=short",
                    "--pretty=%h  %ad  %d  %s",
                ],
            );
            q.text = format!(
                "Branch\n{branch}\n\nRemotes\n{}\n\nStatus\n{}\n\nRecent commits\n{}",
                remotes
                    .trim()
                    .lines()
                    .take(20)
                    .collect::<Vec<_>>()
                    .join("\n"),
                status.trim(),
                history.trim()
            );
            q.note = String::new();
            return q;
        }

        let mut items = 0usize;
        let mut dirs = 0usize;
        let mut bytes = 0u64;
        let mut lines = Vec::new();
        let mut stack = vec![path.to_path_buf()];
        while let Some(dir) = stack.pop() {
            let Ok(entries) = fs::read_dir(&dir) else {
                continue;
            };
            for entry in entries.flatten() {
                let Ok(metadata) = entry.metadata() else {
                    continue;
                };
                items = items.saturating_add(1);
                let name = entry.file_name().to_string_lossy().to_string();
                if metadata.is_dir() {
                    dirs = dirs.saturating_add(1);
                    stack.push(entry.path());
                    if lines.len() < 400 {
                        lines.push(format!("{name}/"));
                    }
                } else {
                    bytes = bytes.saturating_add(metadata.len());
                    if lines.len() < 400 {
                        lines.push(format!("{name}  ({})", util::format_size(metadata.len())));
                    }
                }
            }
            if items > 100_000 {
                break;
            }
        }
        lines.sort();
        q.kind = "folder".into();
        q.text = lines.join("\n");
        q.truncated = items > 400;
        q.note = format!(
            "{} items · {} folders · {}",
            items,
            dirs,
            util::format_size(bytes)
        );
        return q;
    }
    q.size_str = util::format_size(meta.len());
    q.mime = native::mime_type(path, true);
    let ext = listing::extension(&name);
    if ext == "excalidraw" {
        q.kind = "excalidraw".into();
        let (text, truncated, binary) = read_head(path);
        q.text = text;
        q.truncated = truncated;
        q.language = "json".into();
        if binary {
            q.kind = "none".into();
            q.note = Message::key(MessageKey::InfoBinaryFile).to_string();
        }
        return q;
    }
    if ext == "gif" {
        q.kind = "gif".into();
        q.image_url = format!("file://{}", crate::trash::encode_path(path));
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.note.clear();
        return q;
    }
    if listing::is_image_ext(&ext) || q.mime.starts_with("image/") {
        q.kind = "image".into();
        q.image_url = format!("file://{}", crate::trash::encode_path(path));
        // Formats Qt can't decode fall back to a large generated thumbnail.
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.note.clear();
        return q;
    }
    if ext == "pdf" || q.mime == "application/pdf" {
        q.kind = "pdf".into();
        q.page_count = pdf_page_count(path);
        q.media_url = format!("file://{}", crate::trash::encode_path(path));
        q.note = if q.page_count > 0 {
            format!("{} pages", q.page_count)
        } else {
            String::new()
        };
        return q;
    }
    if archive::is_archive(path) {
        q.kind = "archive".into();
        match archive::list(path, "") {
            Ok(entries) => {
                let total = entries.iter().filter(|e| !e.is_dir).count();
                let mut lines: Vec<String> = entries
                    .iter()
                    .take(400)
                    .map(|e| {
                        if e.is_dir {
                            format!("{}/", e.path)
                        } else {
                            format!("{}  ({})", e.path, util::format_size(e.size))
                        }
                    })
                    .collect();
                lines.sort();
                q.text = lines.join("\n");
                q.truncated = entries.len() > 400;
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
    let (_, _, _, thumbable) = listing::classify(&name, false);
    if listing::is_video_ext(&ext) || listing::is_audio_ext(&ext) || thumbable {
        q.kind = if listing::is_video_ext(&ext) {
            "video"
        } else if listing::is_audio_ext(&ext) {
            "audio"
        } else if thumbable {
            "thumbnail"
        } else {
            "media"
        }
        .into();
        q.thumb_id = format!("{}-{}", crate::pane::hex_path(&q.path), meta.mtime());
        q.media_url = format!("file://{}", crate::trash::encode_path(path));
        q.duration = media_duration(path);
        if listing::is_audio_ext(&ext) {
            q.tags = media_tags(path);
        }
        q.note = if q.duration > 0.0 {
            format_duration(q.duration)
        } else {
            Message::key(MessageKey::InfoPressEnter).to_string()
        };
        return q;
    }
    let (text, truncated, binary) = read_head(path);
    if binary {
        q.note = Message::key(MessageKey::InfoBinaryFile).to_string();
        return q;
    }
    q.kind = "text".into();
    q.language = preview_language(&ext).into();
    q.text = text;
    q.truncated = truncated;
    q.note.clear();
    q
}

fn user_name(uid: u32) -> String {
    let mut buf = vec![0i8; 4096];
    let mut pw: libc::passwd = unsafe { std::mem::zeroed() };
    let mut out: *mut libc::passwd = std::ptr::null_mut();
    let rc = unsafe { libc::getpwuid_r(uid, &mut pw, buf.as_mut_ptr(), buf.len(), &mut out) };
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
    let rc = unsafe { libc::getgrgid_r(gid, &mut gr, buf.as_mut_ptr(), buf.len(), &mut out) };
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
fn mount_of(path: &Path) -> Option<(String, String, String)> {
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
    fn quick_look_routes_new_formats() {
        let d = std::env::temp_dir().join(format!("loaf-quick-look-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        fs::write(d.join("drawing.excalidraw"), br#"{"elements":[]}"#).unwrap();
        fs::write(d.join("clip.mp3"), b"not-a-real-file").unwrap();
        fs::write(d.join("document.pdf"), b"%PDF-1.4").unwrap();
        fs::write(d.join("animation.gif"), b"GIF89a").unwrap();

        assert_eq!(quick_look(&d.join("drawing.excalidraw")).kind, "excalidraw");
        assert_eq!(quick_look(&d.join("clip.mp3")).kind, "audio");
        assert_eq!(quick_look(&d.join("document.pdf")).kind, "pdf");
        assert_eq!(quick_look(&d.join("animation.gif")).kind, "gif");
        assert_eq!(quick_look(&d).kind, "folder");

        fs::remove_dir_all(&d).unwrap();
    }
}
