//! GVfs-backed Android MTP / GPhoto2 volume discovery and mounting.
//!
//! Complements KDE's KMTP daemon and ADB on non-KDE desktops (GNOME, Hyprland,
//! Sway, wlroots) where `gvfs-mtp` / `gvfs-gphoto2` expose phones through `gio`.

use crate::drives::Drive;
use crate::message::Message;
use crate::util;
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::thread;
use std::time::Duration;

const MOUNT_PROBE_RETRIES: usize = 10;
const MOUNT_PROBE_DELAY: Duration = Duration::from_millis(150);

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GvfsMtpDevice {
    pub name: String,
    pub scheme: String,
    pub activation_root: String,
    pub unix_device: String,
    pub mount_point: String,
    pub is_mounted: bool,
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3])
                .ok()
                .and_then(|s| u8::from_str_radix(s, 16).ok());
            if let Some(b) = hex {
                out.push(b);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn strip_quotes(s: &str) -> &str {
    let s = s.trim();
    if s.len() >= 2
        && ((s.starts_with('\'') && s.ends_with('\'')) || (s.starts_with('"') && s.ends_with('"')))
    {
        &s[1..s.len() - 1]
    } else {
        s
    }
}

fn leading_indent(line: &str) -> usize {
    line.bytes()
        .take_while(|b| *b == b' ' || *b == b'\t')
        .count()
}

fn friendly_name_from_host(host: &str) -> String {
    let decoded = percent_decode(host).replace('_', " ");
    let trimmed = decoded.trim();
    if trimmed.is_empty() {
        "MTP Device".to_string()
    } else {
        trimmed.to_string()
    }
}

/// True for GVfs MTP / GPhoto2 URIs (excluding Loaf's internal `mtp://loaf/...`).
pub fn is_gvfs_mtp_uri(uri: &str) -> bool {
    let trimmed = uri.trim();
    if trimmed.starts_with("mtp://") {
        !trimmed.starts_with("mtp://loaf/") && trimmed != "mtp://loaf"
    } else {
        trimmed.starts_with("gphoto2://")
    }
}

pub fn extract_scheme_and_host(uri: &str) -> Option<(String, String)> {
    let trimmed = uri.trim();
    let (scheme, rest) = if let Some(rest) = trimmed.strip_prefix("mtp://") {
        if rest == "loaf" || rest.starts_with("loaf/") {
            return None;
        }
        ("mtp", rest)
    } else {
        let rest = trimmed.strip_prefix("gphoto2://")?;
        ("gphoto2", rest)
    };
    let host = rest.split('/').next().unwrap_or("");
    if host.is_empty() {
        return None;
    }
    Some((scheme.to_string(), host.to_string()))
}

fn gvfs_dir() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(format!("/run/user/{}", unsafe { libc::getuid() })))
        .join("gvfs")
}

/// Locates the local GVfs FUSE mount directory for an `mtp://` or `gphoto2://` URI.
pub fn find_mount_point(uri: &str) -> Option<PathBuf> {
    let (scheme, want_host) = extract_scheme_and_host(uri)?;
    let want_decoded = percent_decode(&want_host);
    let prefix = format!("{scheme}:host=");
    let entries = fs::read_dir(gvfs_dir()).ok()?;
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        let Some(rest) = name.strip_prefix(&prefix) else {
            continue;
        };
        let host_part = rest.split(',').next().unwrap_or("");
        if host_part.eq_ignore_ascii_case(&want_host)
            || percent_decode(host_part).eq_ignore_ascii_case(&want_decoded)
        {
            let path = entry.path();
            if path.is_dir() {
                return Some(path);
            }
        }
    }
    None
}

fn merge_device(
    out: &mut Vec<GvfsMtpDevice>,
    index: &mut HashMap<String, usize>,
    mut cand: GvfsMtpDevice,
) {
    if !is_gvfs_mtp_uri(&cand.activation_root) {
        return;
    }
    let Some((scheme, host)) = extract_scheme_and_host(&cand.activation_root) else {
        return;
    };
    cand.scheme = scheme;
    cand.activation_root = format!("{}://{}/", cand.scheme, host);
    if cand.name.is_empty() {
        cand.name = friendly_name_from_host(&host);
    }
    let key = cand.activation_root.to_ascii_lowercase();
    if let Some(&pos) = index.get(&key) {
        let existing = &mut out[pos];
        if existing.name.is_empty() && !cand.name.is_empty() {
            existing.name = cand.name;
        }
        if existing.unix_device.is_empty() && !cand.unix_device.is_empty() {
            existing.unix_device = cand.unix_device;
        }
        if existing.mount_point.is_empty() && !cand.mount_point.is_empty() {
            existing.mount_point = cand.mount_point;
        }
        existing.is_mounted = existing.is_mounted || cand.is_mounted;
        return;
    }
    index.insert(key, out.len());
    out.push(cand);
}

/// Parses `gio mount -li` output into deduplicated GVfs MTP / GPhoto2 devices.
pub fn parse_gio_mount_list(output: &str) -> Vec<GvfsMtpDevice> {
    let mut out = Vec::new();
    let mut index = HashMap::new();

    let mut cur_vol: Option<(usize, GvfsMtpDevice)> = None;
    let mut cur_mnt: Option<(bool, GvfsMtpDevice)> = None;

    let flush_mnt = |cur_vol: &mut Option<(usize, GvfsMtpDevice)>,
                     cur_mnt: &mut Option<(bool, GvfsMtpDevice)>,
                     out: &mut Vec<GvfsMtpDevice>,
                     index: &mut HashMap<String, usize>| {
        if let Some((in_vol, mnt)) = cur_mnt.take() {
            if in_vol {
                if let Some((_, vol)) = cur_vol.as_mut() {
                    vol.is_mounted = true;
                    if vol.activation_root.is_empty() && !mnt.activation_root.is_empty() {
                        vol.activation_root = mnt.activation_root;
                    }
                    if vol.name.is_empty() && !mnt.name.is_empty() {
                        vol.name = mnt.name;
                    }
                }
            } else {
                merge_device(out, index, mnt);
            }
        }
    };

    let flush_vol = |cur_vol: &mut Option<(usize, GvfsMtpDevice)>,
                     out: &mut Vec<GvfsMtpDevice>,
                     index: &mut HashMap<String, usize>| {
        if let Some((_, vol)) = cur_vol.take() {
            merge_device(out, index, vol);
        }
    };

    for line in output.lines() {
        let indent = leading_indent(line);
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix("Volume(") {
            flush_mnt(&mut cur_vol, &mut cur_mnt, &mut out, &mut index);
            flush_vol(&mut cur_vol, &mut out, &mut index);
            let name = rest
                .split_once("):")
                .map(|(_, after)| strip_quotes(after).to_string())
                .unwrap_or_default();
            cur_vol = Some((
                indent,
                GvfsMtpDevice {
                    name,
                    ..Default::default()
                },
            ));
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix("Mount(") {
            let inside_vol = cur_vol.as_ref().is_some_and(|(vi, _)| indent > *vi);
            flush_mnt(&mut cur_vol, &mut cur_mnt, &mut out, &mut index);
            if !inside_vol {
                flush_vol(&mut cur_vol, &mut out, &mut index);
            }
            let name = rest
                .split_once("):")
                .map(|(_, after)| {
                    let after = after.trim();
                    let label = after.split(" -> ").next().unwrap_or(after);
                    strip_quotes(label).to_string()
                })
                .unwrap_or_default();
            let arrow_uri = rest
                .split_once(" -> ")
                .map(|(_, rhs)| strip_quotes(rhs).to_string())
                .unwrap_or_default();
            cur_mnt = Some((
                inside_vol,
                GvfsMtpDevice {
                    name,
                    activation_root: arrow_uri,
                    is_mounted: true,
                    ..Default::default()
                },
            ));
            continue;
        }

        if let Some((key, val)) = trimmed.split_once('=') {
            let key = key.trim();
            let val = strip_quotes(val);
            if let Some((_, mnt)) = cur_mnt.as_mut() {
                if key == "default_location" && is_gvfs_mtp_uri(val) {
                    mnt.activation_root = val.to_string();
                }
            } else if let Some((_, vol)) = cur_vol.as_mut() {
                if key == "activation_root" {
                    vol.activation_root = val.to_string();
                } else if key == "unix-device" {
                    vol.unix_device = val.to_string();
                }
            }
        }
    }

    flush_mnt(&mut cur_vol, &mut cur_mnt, &mut out, &mut index);
    flush_vol(&mut cur_vol, &mut out, &mut index);
    out
}

pub fn list_devices() -> Vec<GvfsMtpDevice> {
    let Some(gio) = util::which("gio") else {
        return Vec::new();
    };
    let mut cmd = if let Some(timeout) = util::which("timeout") {
        let mut c = Command::new(timeout);
        c.args(["--kill-after=1", "3"]).arg(gio);
        c
    } else {
        Command::new(gio)
    };
    cmd.args(["mount", "-li"]).env("LC_ALL", "C");
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return Vec::new();
    }
    let mut devices = parse_gio_mount_list(&out);
    for dev in &mut devices {
        if let Some(mp) = find_mount_point(&dev.activation_root) {
            dev.mount_point = mp.to_string_lossy().to_string();
            dev.is_mounted = true;
        }
    }
    devices
}

pub fn to_drives() -> Vec<Drive> {
    list_devices()
        .into_iter()
        .map(|d| Drive {
            name: Message::raw(d.name).to_string(),
            device: d.activation_root,
            disk: String::new(),
            disk_size_bytes: 0,
            mount_point: d.mount_point,
            is_mounted: d.is_mounted,
            is_external: true,
            is_locked: false,
            is_encrypted: false,
            crypt_device: String::new(),
            fs_type: d.scheme,
            total_bytes: 0,
            used_bytes: 0,
            free_bytes: 0,
            total_str: String::new(),
            used_str: String::new(),
            free_str: String::new(),
            percent: 0.0,
            model: "USB".to_string(),
            provider: "gvfs-mtp".to_string(),
            icon: "device-mobile".to_string(),
            online: true,
            routes: Vec::new(),
        })
        .collect()
}

pub fn mount(uri: &str) -> Result<String, String> {
    if !is_gvfs_mtp_uri(uri) {
        return Err("Not a GVfs MTP device URI".to_string());
    }
    if let Some(mp) = find_mount_point(uri) {
        return Ok(mp.to_string_lossy().to_string());
    }
    let gio =
        util::which("gio").ok_or_else(|| "gio is required to mount Android MTP".to_string())?;
    let mut cmd = if let Some(timeout) = util::which("timeout") {
        let mut c = Command::new(timeout);
        c.args(["--kill-after=2", "15"]).arg(gio);
        c
    } else {
        Command::new(gio)
    };
    cmd.args(["mount", uri]).env("LC_ALL", "C");
    let (ok, out, err) = util::run_capture(cmd, None);
    if !ok {
        let msg = err
            .lines()
            .chain(out.lines())
            .map(str::trim)
            .rfind(|l| !l.is_empty())
            .unwrap_or("Could not mount Android device");
        if !msg.to_ascii_lowercase().contains("already mounted") {
            return Err(msg.to_string());
        }
    }
    for attempt in 0..MOUNT_PROBE_RETRIES {
        if let Some(mp) = find_mount_point(uri) {
            return Ok(mp.to_string_lossy().to_string());
        }
        if attempt + 1 < MOUNT_PROBE_RETRIES {
            thread::sleep(MOUNT_PROBE_DELAY);
        }
    }
    Err("Mounted device folder did not appear in GVfs (is gvfsd-fuse running?)".to_string())
}

pub fn unmount(uri: &str) -> Result<(), String> {
    let target = find_mount_point(uri)
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_else(|| uri.to_string());
    let gio =
        util::which("gio").ok_or_else(|| "gio is required to unmount Android MTP".to_string())?;
    let mut cmd = Command::new(gio);
    cmd.args(["mount", "-u", &target]).env("LC_ALL", "C");
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        return Ok(());
    }
    let msg = err
        .lines()
        .chain(out.lines())
        .map(str::trim)
        .rfind(|l| !l.is_empty())
        .unwrap_or("Could not unmount Android device");
    if msg.to_ascii_lowercase().contains("not mounted") {
        Ok(())
    } else {
        Err(msg.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_gvfs_mtp_and_excludes_internal_loaf_urls() {
        assert!(is_gvfs_mtp_uri("mtp://Google_Pixel_8_ABC/"));
        assert!(is_gvfs_mtp_uri("gphoto2://Canon_EOS_123/"));
        assert!(!is_gvfs_mtp_uri("mtp://loaf/2f6164622f313233/"));
        assert!(!is_gvfs_mtp_uri("mtp://loaf"));
        assert!(!is_gvfs_mtp_uri("/dev/sdb1"));
    }

    #[test]
    fn parses_gio_mount_list_volumes_and_mounts() {
        let sample = r#"
Volume(0): Pixel 8
  Type: GProxyVolume (GProxyVolumeMonitorMTP)
  ids:
   unix-device: '/dev/bus/usb/001/005'
  activation_root=mtp://Google_Pixel_8_1234/
  Mount(0): Pixel 8 -> mtp://Google_Pixel_8_1234/
    Type: GProxyShadowMount
Volume(1): Camera
  Type: GProxyVolume (GProxyVolumeMonitorGPhoto2)
  activation_root=gphoto2://Sony_A7_999/
Mount(1): Pixel 8 -> mtp://Google_Pixel_8_1234/
  default_location=mtp://Google_Pixel_8_1234/
"#;
        let devices = parse_gio_mount_list(sample);
        assert_eq!(devices.len(), 2);
        assert_eq!(devices[0].name, "Pixel 8");
        assert_eq!(devices[0].scheme, "mtp");
        assert_eq!(devices[0].activation_root, "mtp://Google_Pixel_8_1234/");
        assert!(devices[0].is_mounted);
        assert_eq!(devices[1].name, "Camera");
        assert_eq!(devices[1].scheme, "gphoto2");
        assert!(!devices[1].is_mounted);
    }
}
