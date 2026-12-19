//! Optional rclone integration: detects active `fuse.rclone` mounts (including
//! custom `--config` and `--rc-addr` flags), lists configured remotes, and runs
//! common cloud actions (public link, remote info/quota, size, VFS refresh,
//! copy/move to remote). Remote actions are hidden when `rclone` is not installed.

use crate::fsops::Monitor;
use crate::util;
use serde::Serialize;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct RcloneMount {
    pub mount_point: String,
    pub remote: String,
    pub config_path: String,
    pub rc_addr: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct RcloneContext {
    pub available: bool,
    pub in_mount: bool,
    pub remote: String,
    pub remote_path: String,
    pub mount_point: String,
    pub has_rc: bool,
    pub remotes: Vec<String>,
}

fn unescape_mount_field(s: &str) -> String {
    s.replace("\\040", " ")
        .replace("\\011", "\t")
        .replace("\\012", "\n")
        .replace("\\134", "\\")
}

/// Parse a `/proc/self/mounts` line and return `(source, mount_point)` if it is
/// a `fuse.rclone` mount.
fn parse_rclone_mount_line(line: &str) -> Option<(String, String)> {
    let mut parts = line.split_whitespace();
    let src = unescape_mount_field(parts.next()?);
    let target = unescape_mount_field(parts.next()?);
    let fstype = parts.next()?;
    if fstype == "fuse.rclone" {
        Some((src, target))
    } else {
        None
    }
}

/// Extract `(remote, config_path, rc_addr)` from an `rclone mount ...` cmdline
/// matching `mount_point`.
fn parse_rclone_cmdline(args: &[String], mount_point: &str) -> Option<(String, String, String)> {
    let is_rclone = args
        .first()
        .and_then(|a| Path::new(a).file_name())
        .map(|n| n == "rclone")
        .unwrap_or(false);
    if !is_rclone || !args.iter().any(|a| a == mount_point) {
        return None;
    }
    let mount_idx = args.iter().position(|a| a == "mount")?;
    let mut config_path = String::new();
    let mut rc_addr = String::new();
    let mut remote = String::new();

    let mut i = 1;
    while i < args.len() {
        let a = &args[i];
        if a == "--config" && i + 1 < args.len() {
            config_path = args[i + 1].clone();
            i += 2;
            continue;
        }
        if let Some(v) = a.strip_prefix("--config=") {
            config_path = v.to_string();
        } else if a == "--rc-addr" && i + 1 < args.len() {
            rc_addr = args[i + 1].clone();
            i += 2;
            continue;
        } else if let Some(v) = a.strip_prefix("--rc-addr=") {
            rc_addr = v.to_string();
        } else if i > mount_idx && remote.is_empty() && !a.starts_with('-') && a != mount_point {
            remote = a.clone();
        }
        i += 1;
    }
    Some((remote, config_path, rc_addr))
}

fn find_mount_process_meta(mount_point: &str) -> Option<(String, String, String)> {
    let entries = std::fs::read_dir("/proc").ok()?;
    for entry in entries.flatten() {
        let name = entry.file_name();
        let pid_str = name.to_string_lossy();
        if !pid_str.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let Ok(raw) = std::fs::read(entry.path().join("cmdline")) else {
            continue;
        };
        if raw.is_empty() {
            continue;
        }
        let args: Vec<String> = raw
            .split(|&b| b == 0)
            .filter(|s| !s.is_empty())
            .map(|s| String::from_utf8_lossy(s).to_string())
            .collect();
        if let Some(meta) = parse_rclone_cmdline(&args, mount_point) {
            return Some(meta);
        }
    }
    None
}

pub fn detect_mount(path: &Path) -> Option<RcloneMount> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    let mut best: Option<(String, String)> = None;
    for line in mounts.lines() {
        let Some((src, target)) = parse_rclone_mount_line(line) else {
            continue;
        };
        if path.starts_with(&target)
            && best
                .as_ref()
                .map(|(_, prev)| target.len() > prev.len())
                .unwrap_or(true)
        {
            best = Some((src, target));
        }
    }
    let (src, mount_point) = best?;
    let (proc_remote, config_path, rc_addr) =
        find_mount_process_meta(&mount_point).unwrap_or_default();
    let remote = if !proc_remote.is_empty() {
        proc_remote
    } else if src.contains(':') {
        src
    } else {
        format!("{}:", src)
    };
    Some(RcloneMount {
        mount_point,
        remote,
        config_path,
        rc_addr,
    })
}

pub fn remote_path_for(mount: &RcloneMount, path: &Path) -> String {
    let rel = path
        .strip_prefix(&mount.mount_point)
        .ok()
        .map(|p| p.to_string_lossy().trim_start_matches('/').to_string())
        .unwrap_or_default();
    if rel.is_empty() {
        mount.remote.clone()
    } else if mount.remote.ends_with(':') || mount.remote.ends_with('/') {
        format!("{}{}", mount.remote, rel)
    } else {
        format!("{}/{}", mount.remote, rel)
    }
}

pub fn list_remotes() -> Vec<String> {
    let Some(bin) = util::which("rclone") else {
        return Vec::new();
    };
    let mut cmd = Command::new(bin);
    cmd.arg("listremotes");
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return Vec::new();
    }
    out.lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

pub fn context_for(path: &Path) -> RcloneContext {
    if util::which("rclone").is_none() {
        return RcloneContext {
            available: false,
            in_mount: false,
            remote: String::new(),
            remote_path: String::new(),
            mount_point: String::new(),
            has_rc: false,
            remotes: Vec::new(),
        };
    }
    let mount = detect_mount(path);
    let remotes = list_remotes();
    match mount {
        Some(m) => {
            let remote_path = remote_path_for(&m, path);
            RcloneContext {
                available: true,
                in_mount: true,
                remote: m.remote,
                remote_path,
                mount_point: m.mount_point,
                has_rc: !m.rc_addr.is_empty(),
                remotes,
            }
        }
        None => RcloneContext {
            available: !remotes.is_empty(),
            in_mount: false,
            remote: String::new(),
            remote_path: String::new(),
            mount_point: String::new(),
            has_rc: false,
            remotes,
        },
    }
}

fn rclone_cmd(bin: &PathBuf, config_path: &str) -> Command {
    let mut cmd = Command::new(bin);
    if !config_path.is_empty() {
        cmd.args(["--config", config_path]);
    }
    cmd
}

pub fn public_link(path: &Path) -> Result<String, String> {
    let bin = util::which("rclone").ok_or_else(|| "rclone is not installed".to_string())?;
    let mount =
        detect_mount(path).ok_or_else(|| "Selected item is not in an rclone mount".to_string())?;
    let target = remote_path_for(&mount, path);
    let mut cmd = rclone_cmd(&bin, &mount.config_path);
    cmd.args(["link", &target]);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        let url = out.lines().next().unwrap_or("").trim().to_string();
        if url.is_empty() {
            Err("rclone returned an empty link".to_string())
        } else {
            Ok(url)
        }
    } else {
        Err(err.trim().to_string())
    }
}

pub fn refresh_vfs(path: &Path) -> Result<String, String> {
    let bin = util::which("rclone").ok_or_else(|| "rclone is not installed".to_string())?;
    let mount =
        detect_mount(path).ok_or_else(|| "Selected item is not in an rclone mount".to_string())?;
    if mount.rc_addr.is_empty() {
        return Err("rclone mount was not started with --rc".to_string());
    }
    let dir_path = if path.is_dir() {
        path
    } else {
        path.parent().unwrap_or(path)
    };
    let rel = dir_path
        .strip_prefix(&mount.mount_point)
        .ok()
        .map(|p| p.to_string_lossy().trim_start_matches('/').to_string())
        .unwrap_or_default();
    let mut cmd = Command::new(&bin);
    cmd.args(["rc", "--url", &mount.rc_addr, "vfs/refresh"]);
    if !rel.is_empty() {
        cmd.arg(format!("dir={}", rel));
    }
    let (ok, _, err) = util::run_capture(cmd, None);
    if ok {
        Ok("VFS directory cache refreshed".to_string())
    } else {
        Err(err.trim().to_string())
    }
}

pub fn remote_about(path: &Path) -> Result<String, String> {
    let bin = util::which("rclone").ok_or_else(|| "rclone is not installed".to_string())?;
    let mount =
        detect_mount(path).ok_or_else(|| "Selected item is not in an rclone mount".to_string())?;
    let mut cmd = rclone_cmd(&bin, &mount.config_path);
    cmd.args(["about", &mount.remote]);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        let summary = out
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .collect::<Vec<_>>()
            .join("  ·  ");
        Ok(if summary.is_empty() {
            "No quota information available".to_string()
        } else {
            summary
        })
    } else {
        Err(err.trim().to_string())
    }
}

pub fn remote_size(path: &Path) -> Result<String, String> {
    let bin = util::which("rclone").ok_or_else(|| "rclone is not installed".to_string())?;
    let mount =
        detect_mount(path).ok_or_else(|| "Selected item is not in an rclone mount".to_string())?;
    let target = remote_path_for(&mount, path);
    let mut cmd = rclone_cmd(&bin, &mount.config_path);
    cmd.args(["size", &target]);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        let summary = out
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .collect::<Vec<_>>()
            .join("  ·  ");
        Ok(summary)
    } else {
        Err(err.trim().to_string())
    }
}

/// Uploads/copies to a remote, polling `mon` so a long transfer can be
/// cancelled. The child is killed on cancel instead of being left running.
pub fn transfer_to_remote(
    path: &Path,
    remote: &str,
    is_move: bool,
    mon: &dyn Monitor,
) -> Result<String, String> {
    let bin = util::which("rclone").ok_or_else(|| "rclone is not installed".to_string())?;
    transfer_with_bin(&bin, path, remote, is_move, mon)
}

fn transfer_with_bin(
    bin: &Path,
    path: &Path,
    remote: &str,
    is_move: bool,
    mon: &dyn Monitor,
) -> Result<String, String> {
    let subcmd = if is_move { "move" } else { "copy" };
    let dest = if path.is_dir() {
        let name = path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        if remote.ends_with(':') || remote.ends_with('/') {
            format!("{}{}", remote, name)
        } else {
            format!("{}/{}", remote, name)
        }
    } else {
        remote.to_string()
    };
    let mut cmd = Command::new(bin);
    cmd.args([subcmd, &path.to_string_lossy(), &dest])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    let mut err_pipe = child.stderr.take();
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        if let Some(e) = err_pipe.as_mut() {
            let _ = e.read_to_string(&mut s);
        }
        s
    });
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                let err = reader.join().unwrap_or_default();
                if status.success() {
                    return Ok(format!(
                        "{} to {}",
                        if is_move { "Moved" } else { "Uploaded" },
                        dest
                    ));
                }
                return Err(err.trim().to_string());
            }
            Ok(None) => {
                if mon.cancelled() {
                    let _ = child.kill();
                    let _ = child.wait();
                    let _ = reader.join();
                    return Err(crate::message::Message::key(
                        crate::message::MessageKey::ArchiveErrorCancelled,
                    )
                    .to_string());
                }
                std::thread::sleep(Duration::from_millis(80));
            }
            Err(e) => {
                let _ = child.kill();
                let _ = child.wait();
                let _ = reader.join();
                return Err(e.to_string());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::message::{Message, MessageKey};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Instant;

    struct CancelAfterPolls {
        polls: AtomicUsize,
        after: usize,
    }
    impl Monitor for CancelAfterPolls {
        fn cancelled(&self) -> bool {
            self.polls.fetch_add(1, Ordering::SeqCst) + 1 >= self.after
        }
        fn advance(&self, _bytes: u64, _current: &Path) {}
    }

    #[test]
    fn rclone_transfer_polls_and_kills_child_on_cancel() {
        let d = std::env::temp_dir().join(format!("loaf-rclone-cancel-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let stub = d.join("rclone");
        std::fs::write(&stub, "#!/bin/sh\nexec sleep 30\n").unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&stub, std::fs::Permissions::from_mode(0o755)).unwrap();
        let mon = CancelAfterPolls {
            polls: AtomicUsize::new(0),
            after: 2,
        };
        let start = Instant::now();
        let err = transfer_with_bin(
            &stub,
            Path::new("/tmp/loaf-rclone-input"),
            "remote:",
            false,
            &mon,
        )
        .unwrap_err();
        assert_eq!(
            err,
            Message::key(MessageKey::ArchiveErrorCancelled).to_string()
        );
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "child was not killed promptly"
        );
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn parses_rclone_mount_and_cmdline() {
        let line = "Personal\\040Drive /home/alice/Personal\\040Drive fuse.rclone rw,relatime 0 0";
        let (src, target) = parse_rclone_mount_line(line).unwrap();
        assert_eq!(src, "Personal Drive");
        assert_eq!(target, "/home/alice/Personal Drive");

        let args: Vec<String> = [
            "/usr/bin/rclone",
            "--config",
            "/tmp/rclone.conf",
            "mount",
            "gdrive:",
            "/home/alice/Personal Drive",
            "--rc",
            "--rc-addr",
            "unix:///tmp/rc.sock",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        let (remote, cfg, rc) = parse_rclone_cmdline(&args, "/home/alice/Personal Drive").unwrap();
        assert_eq!(remote, "gdrive:");
        assert_eq!(cfg, "/tmp/rclone.conf");
        assert_eq!(rc, "unix:///tmp/rc.sock");
    }

    #[test]
    fn builds_remote_path() {
        let mount = RcloneMount {
            mount_point: "/mnt/gdrive".into(),
            remote: "gdrive:".into(),
            config_path: String::new(),
            rc_addr: String::new(),
        };
        assert_eq!(
            remote_path_for(&mount, Path::new("/mnt/gdrive/Docs/report.pdf")),
            "gdrive:Docs/report.pdf"
        );
        assert_eq!(remote_path_for(&mount, Path::new("/mnt/gdrive")), "gdrive:");
    }
}

// ---- Cloud accounts: rclone remotes as drives -------------------------------

/// A device id for an rclone remote: `rclone://<name>`.
pub fn device_uri(name: &str) -> String {
    format!("rclone://{name}")
}

pub fn parse_device(uri: &str) -> Option<&str> {
    uri.strip_prefix("rclone://").filter(|n| is_remote_name(n))
}

/// rclone allows letters, digits, `_ - . + @` and spaces (not leading).
fn is_remote_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with(['-', ' '])
        && name
            .chars()
            .all(|c| c.is_alphanumeric() || "_-.+@ ".contains(c))
}

/// `rclone listremotes --long`: `name:   type` per line.
fn parse_remotes_long(out: &str) -> Vec<(String, String)> {
    out.lines()
        .filter_map(|line| {
            let (name, kind) = line.rsplit_once(':')?;
            let name = name.trim();
            is_remote_name(name).then(|| (name.to_string(), kind.trim().to_string()))
        })
        .collect()
}

/// The service behind an rclone backend type, for the drive's subtitle.
fn service_name(kind: &str) -> String {
    match kind {
        "drive" => "Google Drive",
        "gphotos" => "Google Photos",
        "onedrive" => "OneDrive",
        "dropbox" => "Dropbox",
        "box" => "Box",
        "mega" => "MEGA",
        "pcloud" => "pCloud",
        "protondrive" => "Proton Drive",
        "iclouddrive" => "iCloud Drive",
        "s3" => "S3",
        "b2" => "Backblaze B2",
        "webdav" => "WebDAV",
        "sftp" => "SFTP",
        "ftp" => "FTP",
        "smb" => "SMB",
        "yandex" => "Yandex Disk",
        "koofr" => "Koofr",
        "jottacloud" => "Jottacloud",
        "seafile" => "Seafile",
        "filen" => "Filen",
        other => other,
    }
    .to_string()
}

fn icon_for(kind: &str) -> &'static str {
    match kind {
        "drive" | "gphotos" => "google-drive-logo",
        "dropbox" => "dropbox-logo",
        _ => "cloud",
    }
}

/// Where Loaf mounts a remote: a folder named after it in the runtime dir.
fn mount_dir(name: &str) -> PathBuf {
    let runtime = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    runtime.join("loaf-cloud").join(name)
}

/// Mount points of active rclone mounts, by remote name.
fn active_mounts(mounts: &str) -> Vec<(String, String)> {
    mounts
        .lines()
        .filter_map(parse_rclone_mount_line)
        .map(|(src, target)| {
            let name = src.split_once(':').map(|(n, _)| n).unwrap_or(&src);
            (name.trim().to_string(), target)
        })
        .collect()
}

/// Every configured rclone remote as a drive; mounted ones open directly,
/// the others mount when opened.
pub fn to_drives() -> Vec<crate::drives::Drive> {
    let Some(bin) = util::which("rclone") else {
        return Vec::new();
    };
    let mut cmd = Command::new(bin);
    cmd.args(["listremotes", "--long"]);
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return Vec::new();
    }
    let mounts = std::fs::read_to_string("/proc/self/mounts").unwrap_or_default();
    let active = active_mounts(&mounts);
    parse_remotes_long(&out)
        .into_iter()
        .map(|(name, kind)| {
            let mount_point = active
                .iter()
                .find(|(n, _)| *n == name)
                .map(|(_, t)| t.clone())
                .unwrap_or_default();
            let (total, free) = if mount_point.is_empty() {
                (0, 0)
            } else {
                crate::drives::statvfs(&mount_point).unwrap_or((0, 0))
            };
            let used = total.saturating_sub(free);
            let size = |b: u64| {
                if total > 0 {
                    util::format_size(b)
                } else {
                    String::new()
                }
            };
            crate::drives::Drive {
                name: crate::message::Message::raw(name.clone()).to_string(),
                device: device_uri(&name),
                disk: String::new(),
                disk_size_bytes: 0,
                is_mounted: !mount_point.is_empty(),
                mount_point,
                is_external: true,
                is_locked: false,
                is_encrypted: false,
                crypt_device: String::new(),
                fs_type: "rclone".to_string(),
                total_bytes: total,
                used_bytes: used,
                free_bytes: free,
                total_str: size(total),
                used_str: size(used),
                free_str: size(free),
                percent: if total > 0 {
                    (used as f64 / total as f64 * 1000.0).round() / 10.0
                } else {
                    0.0
                },
                model: service_name(&kind),
                provider: "rclone".to_string(),
                icon: icon_for(&kind).to_string(),
                online: true,
                routes: Vec::new(),
            }
        })
        .collect()
}

/// Mounts a remote (or finds its existing mount) and returns the folder.
pub fn mount_remote(name: &str) -> Result<String, String> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").unwrap_or_default();
    if let Some((_, target)) = active_mounts(&mounts).into_iter().find(|(n, _)| n == name) {
        return Ok(target);
    }
    let bin = util::which("rclone").ok_or("rclone isn't installed")?;
    let dir = mount_dir(name);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    // Runs in the background on its own; its log says why when it fails.
    let log_path = dir.with_extension("log");
    let log = std::fs::File::create(&log_path).map_err(|e| e.to_string())?;
    let mut cmd = Command::new(bin);
    cmd.args(["mount", &format!("{name}:")])
        .arg(&dir)
        .args(["--vfs-cache-mode", "writes", "--volname", name])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(log);
    {
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
    }
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
    let target = dir.to_string_lossy().into_owned();
    loop {
        let mounts = std::fs::read_to_string("/proc/self/mounts").unwrap_or_default();
        if active_mounts(&mounts).iter().any(|(_, t)| *t == target) {
            // Reap it whenever it exits, so it never lingers as a zombie.
            std::thread::spawn(move || {
                let _ = child.wait();
            });
            let _ = std::fs::remove_file(&log_path);
            return Ok(target);
        }
        let exited = matches!(child.try_wait(), Ok(Some(_)));
        if exited || std::time::Instant::now() > deadline {
            if !exited {
                let _ = child.kill();
                let _ = child.wait();
            }
            let text = std::fs::read_to_string(&log_path).unwrap_or_default();
            let _ = std::fs::remove_file(&log_path);
            let _ = std::fs::remove_dir(&dir);
            return Err(mount_error(&text));
        }
        std::thread::sleep(std::time::Duration::from_millis(150));
    }
}

/// The useful part of rclone's log: the first error, without its timestamp.
fn mount_error(log: &str) -> String {
    let line = log
        .lines()
        .find(|l| {
            l.contains("ERROR") || l.contains("CRITICAL") || l.contains("NOTICE: mount helper")
        })
        .or_else(|| log.lines().rfind(|l| !l.trim().is_empty()))
        .unwrap_or("rclone couldn't connect");
    let line = line
        .split_once(" : ")
        .or_else(|| line.split_once(": "))
        .map(|(_, m)| m)
        .unwrap_or(line);
    line.trim().trim_start_matches("Fatal error: ").to_string()
}

/// Unmounts a remote that Loaf or anything else mounted.
pub fn unmount_remote(name: &str) -> Result<(), String> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").unwrap_or_default();
    let Some((_, target)) = active_mounts(&mounts).into_iter().find(|(n, _)| n == name) else {
        return Ok(());
    };
    let tool = util::which("fusermount3")
        .or_else(|| util::which("fusermount"))
        .ok_or("fusermount not found")?;
    let mut cmd = Command::new(tool);
    cmd.args(["-u", &target]);
    let (ok, _, err) = util::run_capture(cmd, None);
    if !ok {
        return Err(err.trim().to_string());
    }
    // Remove the folder only if it is the one Loaf made.
    if Path::new(&target) == mount_dir(name) {
        let _ = std::fs::remove_dir(&target);
    }
    Ok(())
}

/// The remote a path inside one of its mounts belongs to: mount root and name.
pub fn cloud_mount_for_path(path: &Path) -> Option<(PathBuf, String)> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    active_mounts(&mounts)
        .into_iter()
        .map(|(name, target)| (PathBuf::from(target), name))
        .filter(|(root, _)| path.starts_with(root))
        .max_by_key(|(root, _)| root.as_os_str().len())
}

/// Opens a terminal running `rclone config`, where accounts are added.
pub fn open_config() -> Result<(), String> {
    let bin = util::which("rclone").ok_or("rclone isn't installed")?;
    let (term, prefix) = crate::apps::preferred_terminal_command().ok_or_else(|| {
        crate::message::Message::key(crate::message::MessageKey::NotifyNoTerminal).to_string()
    })?;
    Command::new(term)
        .args(prefix)
        .arg(bin)
        .arg("config")
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[cfg(test)]
mod cloud_tests {
    use super::*;

    #[test]
    fn reads_long_remote_lists() {
        let out = "gdrive:      drive\nwork box:    onedrive\n-bad:  s3\n";
        assert_eq!(
            parse_remotes_long(out),
            vec![
                ("gdrive".to_string(), "drive".to_string()),
                ("work box".to_string(), "onedrive".to_string())
            ]
        );
        assert_eq!(service_name("onedrive"), "OneDrive");
        assert_eq!(service_name("weird"), "weird");
    }

    #[test]
    fn finds_rclone_mounts_by_remote() {
        let mounts = "gdrive: /run/user/1/loaf-cloud/gdrive fuse.rclone rw 0 0\nphotos:Albums /home/u/Pics fuse.rclone rw 0 0\n/dev/sda1 / ext4 rw 0 0\n";
        assert_eq!(
            active_mounts(mounts),
            vec![
                (
                    "gdrive".to_string(),
                    "/run/user/1/loaf-cloud/gdrive".to_string()
                ),
                ("photos".to_string(), "/home/u/Pics".to_string())
            ]
        );
    }

    #[test]
    fn mount_errors_drop_the_log_prefix() {
        let log = "2026/12/15 17:16:25 NOTICE: mount helper error: fusermount3: mount failed: Operation not permitted\n2026/12/15 17:16:25 CRITICAL: Fatal error: failed to mount FUSE fs\n";
        assert_eq!(
            mount_error(log),
            "mount helper error: fusermount3: mount failed: Operation not permitted"
        );
        assert_eq!(
            mount_error("2026/12/15 10:00:00 CRITICAL: Failed to create file system for \"x:\": didn't find section in config file\n"),
            "Failed to create file system for \"x:\": didn't find section in config file"
        );
    }

    #[test]
    fn device_ids_only_take_remote_names() {
        assert_eq!(parse_device("rclone://gdrive"), Some("gdrive"));
        assert_eq!(parse_device("rclone://--config=x"), None);
        assert_eq!(parse_device("rclone://a/b"), None);
    }
}

#[cfg(test)]
mod live_cloud_check {
    /// Run by hand with rclone installed and RCLONE_CONFIG naming a config
    /// with a `TestCloud` remote: `cargo test live_rclone -- --ignored`.
    #[test]
    #[ignore]
    fn live_rclone_mount_round_trip() {
        let drives = super::to_drives();
        let d = drives
            .iter()
            .find(|d| d.device == "rclone://TestCloud")
            .expect("remote listed");
        assert!(!d.is_mounted);
        let path = super::mount_remote("TestCloud").expect("mounts");
        assert!(
            std::path::Path::new(&path).join("Docs/a.txt").exists(),
            "{path}"
        );
        let again = super::to_drives();
        let d = again
            .iter()
            .find(|d| d.device == "rclone://TestCloud")
            .unwrap();
        assert!(d.is_mounted && d.mount_point == path);
        assert!(super::cloud_mount_for_path(&std::path::Path::new(&path).join("Docs")).is_some());
        super::unmount_remote("TestCloud").expect("unmounts");
        assert!(!std::path::Path::new(&path).exists());
    }
}
