//! KDE Connect integration: list paired devices, mount SFTP, share files.

use crate::device_page::{Battery, State};
use crate::drives::Drive;
use crate::message::{Message, MessageKey};
use crate::util;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Mutex;

#[derive(Clone, Debug)]
pub struct ConnectedDevice {
    pub id: String,
    pub name: String,
    pub device_type: String,
    pub mount_point: String,
    pub is_mounted: bool,
    pub is_reachable: bool,
}

fn kdeconnect_cli() -> Option<std::path::PathBuf> {
    util::which("kdeconnect-cli")
}

pub fn is_available() -> bool {
    kdeconnect_cli().is_some()
}

fn run_kdeconnect(args: &[&str]) -> Result<String, String> {
    let bin = kdeconnect_cli().ok_or_else(|| "kdeconnect-cli not found".to_string())?;
    let mut cmd = Command::new(bin);
    cmd.args(args);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        Ok(out)
    } else {
        let msg = err
            .lines()
            .map(str::trim)
            .rfind(|l| !l.is_empty())
            .or_else(|| out.lines().map(str::trim).rfind(|l| !l.is_empty()))
            .unwrap_or("kdeconnect-cli failed");
        Err(msg.to_string())
    }
}

fn dbus_get_string(device_id: &str, property: &str) -> Option<String> {
    let path = format!("/modules/kdeconnect/devices/{}", device_id);
    // Try gdbus first, then qdbus variants.
    let gdbus = util::which("gdbus");
    if let Some(bin) = gdbus {
        let mut cmd = Command::new(bin);
        cmd.args([
            "call",
            "--session",
            "--dest",
            "org.kde.kdeconnect",
            "--object-path",
            &path,
            "--method",
            "org.freedesktop.DBus.Properties.Get",
            "org.kde.kdeconnect.device",
            property,
        ]);
        let (ok, out, _) = util::run_capture(cmd, None);
        if ok {
            if let Some(v) = parse_gdbus_variant_string(&out) {
                return Some(v);
            }
        }
    }
    for name in ["qdbus6", "qdbus-qt6", "qdbus"] {
        let Some(bin) = util::which(name) else {
            continue;
        };
        let mut cmd = Command::new(bin);
        cmd.args([
            "org.kde.kdeconnect",
            &path,
            &format!("org.kde.kdeconnect.device.{}", property),
        ]);
        let (ok, out, _) = util::run_capture(cmd, None);
        if ok {
            let v = out.trim();
            if !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    None
}

fn parse_gdbus_variant_string(out: &str) -> Option<String> {
    // gdbus prints: (<'phone'>,) or (<'value'>,)
    let s = out.trim();
    let start = s.find('\'')?;
    let rest = &s[start + 1..];
    let end = rest.rfind('\'')?;
    Some(rest[..end].to_string())
}

fn device_type(id: &str) -> String {
    dbus_get_string(id, "type").unwrap_or_else(|| "phone".to_string())
}

pub fn mount_point(id: &str) -> Option<String> {
    let out = run_kdeconnect(&["-d", id, "--get-mount-point"]).ok()?;
    let p = out.lines().map(str::trim).find(|l| !l.is_empty())?;
    let path = Path::new(p);
    if path.is_dir() {
        Some(p.to_string())
    } else {
        None
    }
}

pub fn device_uri(id: &str) -> String {
    format!("kdeconnect://{}", id)
}

pub fn parse_device_id(uri: &str) -> Option<&str> {
    uri.strip_prefix("kdeconnect://")
        .filter(|id| is_device_id(id))
}

/// Calls a method on the KDE Connect daemon and returns gdbus's printed reply.
fn daemon_call(method: &str, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new(util::which("gdbus")?);
    cmd.args([
        "call",
        "--session",
        "--dest",
        "org.kde.kdeconnect",
        "--object-path",
        "/modules/kdeconnect",
        "--method",
        &format!("org.kde.kdeconnect.daemon.{method}"),
    ]);
    cmd.args(args);
    let (ok, out, _) = util::run_capture(cmd, None);
    ok.then_some(out)
}

/// The quoted strings in a gdbus reply, in order: `(['a', 'b'],)` or
/// `({'id': 'name'},)`. Handles `\'` and `\\` escapes inside them.
fn quoted_strings(out: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut chars = out.chars();
    while let Some(c) = chars.next() {
        if c != '\'' {
            continue;
        }
        let mut cur = String::new();
        while let Some(c) = chars.next() {
            match c {
                '\\' => {
                    if let Some(next) = chars.next() {
                        cur.push(next);
                    }
                }
                '\'' => break,
                _ => cur.push(c),
            }
        }
        found.push(cur);
    }
    found
}

/// Paired devices as (id, name, reachable now).
fn paired_from_daemon() -> Option<Vec<(String, String, bool)>> {
    let names = quoted_strings(&daemon_call("deviceNames", &["false", "true"])?);
    let reachable = quoted_strings(&daemon_call("devices", &["true", "true"])?);
    let mut it = names.into_iter();
    let mut out = Vec::new();
    while let (Some(id), Some(name)) = (it.next(), it.next()) {
        let online = reachable.contains(&id);
        out.push((id, name, online));
    }
    Some(out)
}

/// Where a device stands with the daemon.
pub fn state(id: &str) -> State {
    match paired_from_daemon() {
        Some(paired) => match paired.into_iter().find(|(pid, _, _)| pid == id) {
            Some((_, _, true)) => State::Online,
            Some(_) => State::Offline,
            None => State::Unpaired,
        },
        // `list_paired` falls back to the command line tool the same way.
        None if list_reachable().iter().any(|d| d.id == id) => State::Online,
        None => State::Closed,
    }
}

/// Battery as the phone last reported it; None until it has.
pub fn battery(id: &str) -> Option<Battery> {
    if !is_device_id(id) {
        return None;
    }
    let mut cmd = Command::new(util::which("gdbus")?);
    cmd.args([
        "call",
        "--session",
        "--dest",
        "org.kde.kdeconnect",
        "--object-path",
        &format!("/modules/kdeconnect/devices/{id}/battery"),
        "--method",
        "org.freedesktop.DBus.Properties.GetAll",
        "org.kde.kdeconnect.device.battery",
    ]);
    let (ok, out, _) = util::run_capture(cmd, None);
    ok.then(|| parse_battery(&out)).flatten()
}

/// `({'charge': <84>, 'isCharging': <true>},)`; the charge is -1 while unknown.
fn parse_battery(out: &str) -> Option<Battery> {
    let value = |key: &str| {
        let rest = out.split_once(&format!("'{key}': <"))?.1;
        Some(rest.split_once('>')?.0.trim())
    };
    Some(Battery {
        level: value("charge")?.parse::<u8>().ok()?.min(100),
        charging: value("isCharging") == Some("true"),
    })
}

static NAMES: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn remember_names(devices: &[ConnectedDevice]) {
    if let Ok(mut names) = NAMES.lock() {
        let map = names.get_or_insert_with(HashMap::new);
        for d in devices {
            map.insert(d.id.clone(), d.name.clone());
        }
    }
}

fn known_name(id: &str) -> Option<String> {
    NAMES.lock().ok()?.as_ref()?.get(id).cloned()
}

/// Paired devices, reachable or not, so an offline phone still shows up and
/// can say why it won't open. Falls back to reachable ones when the daemon
/// can't be asked directly.
pub fn list_paired() -> Vec<ConnectedDevice> {
    if kdeconnect_cli().is_none() {
        return vec![];
    }
    let Some(pairs) = paired_from_daemon() else {
        return list_reachable();
    };
    let devices: Vec<ConnectedDevice> = pairs
        .into_iter()
        .filter(|(id, name, _)| is_device_id(id) && !name.is_empty())
        .map(|(id, name, is_reachable)| {
            let mp = if is_reachable {
                mount_point(&id).unwrap_or_default()
            } else {
                String::new()
            };
            ConnectedDevice {
                device_type: device_type(&id),
                is_mounted: !mp.is_empty(),
                mount_point: mp,
                is_reachable,
                id,
                name,
            }
        })
        .collect();
    remember_names(&devices);
    devices
}

fn is_device_id(id: &str) -> bool {
    !id.is_empty() && id.chars().all(|c| c.is_ascii_hexdigit() || c == '_')
}

/// The phone a path inside a KDE Connect mount belongs to: its mount root and
/// name. The daemon mounts each phone at a folder named after its id.
pub fn mount_for_path(path: &Path) -> Option<(PathBuf, String)> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    mounts.lines().find_map(|line| {
        let mut fields = line.split(' ');
        let (_src, target, fs) = (fields.next()?, fields.next()?, fields.next()?);
        if fs != "fuse.sshfs" {
            return None;
        }
        let root = PathBuf::from(target.replace("\\040", " "));
        if !path.starts_with(&root) {
            return None;
        }
        let id = root.file_name()?.to_string_lossy().into_owned();
        Some((root, known_name(&id)?))
    })
}

/// Why a folder inside a KDE Connect mount could not be read, when its phone
/// has dropped off: the sshfs mount stays behind and only fails with I/O or
/// "not connected" errors.
pub fn offline_reason(dir: &Path) -> Option<String> {
    let (root, name) = mount_for_path(dir)?;
    let id = root.file_name()?.to_string_lossy().into_owned();
    let reachable = paired_from_daemon()?
        .into_iter()
        .find(|(pid, _, _)| *pid == id)
        .map(|(_, _, reachable)| reachable)?;
    (!reachable).then(|| {
        Message::key(MessageKey::PhoneOffline)
            .text(name)
            .to_string()
    })
}

pub fn list_reachable() -> Vec<ConnectedDevice> {
    let Some(_) = kdeconnect_cli() else {
        return vec![];
    };
    let out = match run_kdeconnect(&["-a", "--id-name-only"]) {
        Ok(o) => o,
        Err(_) => return vec![],
    };
    let mut devices = Vec::new();
    for line in out.lines() {
        let line = line.trim();
        if line.is_empty() || line.ends_with("devices found") {
            continue;
        }
        // Format: "<id> <name>" (id-name-only) or "0 devices found"
        let Some((id, name)) = line.split_once(char::is_whitespace) else {
            continue;
        };
        let id = id.trim();
        let name = name.trim();
        if id.is_empty() || name.is_empty() {
            continue;
        }
        if !is_device_id(id) {
            continue;
        }
        let dtype = device_type(id);
        let mp = mount_point(id).unwrap_or_default();
        let is_mounted = !mp.is_empty() && Path::new(&mp).is_dir();
        devices.push(ConnectedDevice {
            id: id.to_string(),
            name: name.to_string(),
            device_type: dtype,
            mount_point: mp,
            is_mounted,
            is_reachable: true,
        });
    }
    remember_names(&devices);
    devices
}

pub fn icon_for(device_type: &str) -> &'static str {
    match device_type {
        "tablet" => "device-tablet",
        "desktop" | "laptop" => "laptop",
        "tv" => "television",
        _ => "device-mobile",
    }
}

pub fn to_drives() -> Vec<Drive> {
    list_paired()
        .into_iter()
        .map(|d| Drive {
            name: Message::raw(d.name).to_string(),
            device: device_uri(&d.id),
            disk: String::new(),
            disk_size_bytes: 0,
            mount_point: d.mount_point.clone(),
            is_mounted: d.is_mounted,
            is_external: true,
            is_locked: false,
            is_encrypted: false,
            crypt_device: String::new(),
            fs_type: "kdeconnect".to_string(),
            total_bytes: 0,
            used_bytes: 0,
            free_bytes: 0,
            total_str: String::new(),
            used_str: String::new(),
            free_str: String::new(),
            percent: 0.0,
            model: d.device_type.clone(),
            provider: "kdeconnect".to_string(),
            icon: icon_for(&d.device_type).to_string(),
            online: d.is_reachable,
            routes: Vec::new(),
        })
        .collect()
}

pub fn mount(id: &str) -> Result<String, String> {
    if let Some(device) = list_paired().into_iter().find(|d| d.id == id) {
        if !device.is_reachable {
            return Err(Message::key(MessageKey::PhoneOffline)
                .text(device.name)
                .to_string());
        }
    }
    run_kdeconnect(&["-d", id, "--mount"])?;
    // kdeconnect-cli --mount may return before mount is ready; poll briefly.
    for _ in 0..20 {
        if let Some(p) = mount_point(id) {
            return Ok(p);
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    Err("Mounted, but mount point was not found".to_string())
}

pub fn unmount(id: &str) -> Result<(), String> {
    let mp = mount_point(id).ok_or_else(|| "Device is not mounted".to_string())?;
    // Try fusermount3, fusermount, then umount.
    for (bin_name, args) in [
        ("fusermount3", vec!["-u", mp.as_str()]),
        ("fusermount", vec!["-u", mp.as_str()]),
        ("umount", vec![mp.as_str()]),
    ] {
        let Some(bin) = util::which(bin_name) else {
            continue;
        };
        let mut cmd = Command::new(bin);
        cmd.args(&args);
        let (ok, _, err) = util::run_capture(cmd, None);
        if ok {
            return Ok(());
        }
        // If busy, report that error
        let lower = err.to_lowercase();
        if lower.contains("busy") {
            return Err(err
                .lines()
                .rfind(|l| !l.trim().is_empty())
                .unwrap_or("Device is busy")
                .trim()
                .to_string());
        }
    }
    Err("Could not unmount KDE Connect device (fusermount/umount not found or failed)".to_string())
}

pub fn share_files(id: &str, paths: &[String]) -> Result<(), String> {
    if let Some(device) = list_paired().into_iter().find(|d| d.id == id) {
        if !device.is_reachable {
            return Err(Message::key(MessageKey::PhoneOffline)
                .text(device.name)
                .to_string());
        }
    }
    for path in paths {
        let p = Path::new(path);
        if !p.exists() {
            return Err(format!("File not found: {}", path));
        }
        run_kdeconnect(&["-d", id, "--share", path])?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quoted_strings_reads_gdbus_lists_and_maps() {
        assert_eq!(quoted_strings("(['a1', 'b2'],)"), vec!["a1", "b2"]);
        assert_eq!(
            quoted_strings("({'a1': 'Pixel 9', 'b2': 'Bob\\'s tab'},)"),
            vec!["a1", "Pixel 9", "b2", "Bob's tab"]
        );
        assert!(quoted_strings("(@as [],)").is_empty());
    }

    #[test]
    fn reads_battery_properties() {
        assert_eq!(
            parse_battery("({'charge': <84>, 'isCharging': <true>},)"),
            Some(Battery {
                level: 84,
                charging: true
            })
        );
        assert_eq!(
            parse_battery("({'charge': <-1>, 'isCharging': <false>},)"),
            None
        );
        assert_eq!(parse_battery("(@a{sv} {},)"), None);
    }

    #[test]
    fn device_ids_are_hex_or_underscored() {
        assert!(is_device_id("0a1b2c3d4e5f"));
        assert!(is_device_id("a1b2_c3d4"));
        assert!(!is_device_id("../etc"));
        assert!(!is_device_id(""));
    }
}
