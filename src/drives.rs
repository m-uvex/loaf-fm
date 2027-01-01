//! Devices for the sidebar and This PC: block volumes via lsblk/UDisks,
//! and optional USB MTP phones via KDE's session D-Bus service.

use crate::fsops::Monitor;
use crate::message::{Message, MessageKey};
use crate::util::{self, which};
use serde::Serialize;
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Drive {
    pub name: String,
    pub device: String,
    /// The whole disk this partition belongs to (for power-off/eject).
    pub disk: String,
    pub disk_size_bytes: u64,
    pub mount_point: String,
    pub is_mounted: bool,
    pub is_external: bool,
    /// LUKS container that still needs unlocking.
    pub is_locked: bool,
    /// Lives inside an unlocked LUKS container (`crypt_device`).
    pub is_encrypted: bool,
    pub crypt_device: String,
    pub fs_type: String,
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub free_bytes: u64,
    pub total_str: String,
    pub used_str: String,
    pub free_str: String,
    pub percent: f64,
    pub model: String,
    /// Provider kind: "block" (default) or "mtp".
    pub provider: String,
    /// Icon override (e.g. "device-mobile" for phones).
    pub icon: String,
    /// For phones: reachable right now (paired but away is false).
    pub online: bool,
    /// For phones: every connection to the same device, best first, as
    /// (provider, device). The entry itself is the first; the rest are
    /// fallbacks for sending.
    pub routes: Vec<(String, String)>,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct FlashTarget {
    pub device: String,
    pub name: String,
    pub model: String,
    pub size_bytes: u64,
    pub is_mounted: bool,
}

pub fn statvfs(mount: &str) -> Option<(u64, u64)> {
    let c = std::ffi::CString::new(mount).ok()?;
    let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(c.as_ptr(), &mut st) } != 0 {
        return None;
    }
    // statvfs fields are narrower than u64 on some targets.
    #[allow(clippy::unnecessary_cast)]
    let total = st.f_blocks as u64 * st.f_frsize as u64;
    #[allow(clippy::unnecessary_cast)]
    let free = st.f_bavail as u64 * st.f_frsize as u64;
    Some((total, free))
}

fn sysfs_removable(name: &str) -> bool {
    let block = Path::new("/sys/class/block").join(name);
    if let Ok(real) = std::fs::canonicalize(&block) {
        if real.to_string_lossy().contains("/usb") {
            return true;
        }
    }
    std::fs::read_to_string(Path::new("/sys/block").join(name).join("removable"))
        .map(|s| s.trim() == "1")
        .unwrap_or(false)
}

fn s<'a>(v: &'a serde_json::Value, k: &str) -> &'a str {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("")
}

fn b(v: &serde_json::Value, k: &str) -> bool {
    match v.get(k) {
        Some(serde_json::Value::Bool(x)) => *x,
        Some(serde_json::Value::String(x)) => x == "1",
        Some(serde_json::Value::Number(n)) => n.as_u64() == Some(1),
        _ => false,
    }
}

fn mountpoint_of(v: &serde_json::Value) -> String {
    // util-linux >= 2.37 reports "mountpoints": [...]; older "mountpoint".
    if let Some(arr) = v.get("mountpoints").and_then(|m| m.as_array()) {
        let mut valid: Vec<&str> = arr
            .iter()
            .filter_map(|m| m.as_str())
            .filter(|m| !m.is_empty())
            .collect();
        // Sort candidate mountpoints stably: category priority, then shortest path, then lexical tiebreak.
        fn score(m: &str) -> u8 {
            if m == "/" {
                0
            } else if m == "/home" {
                1
            } else if m.starts_with("/home/") {
                2
            } else if m.starts_with("/media/") || m.starts_with("/run/media/") {
                3
            } else if m.starts_with("/mnt/") {
                4
            } else if !m.starts_with("/var/")
                && !m.starts_with("/srv")
                && !m.starts_with("/root")
                && !m.starts_with("/nix")
            {
                5
            } else {
                6
            }
        }
        valid.sort_by(|a, b| {
            score(a)
                .cmp(&score(b))
                .then_with(|| a.len().cmp(&b.len()))
                .then_with(|| a.cmp(b))
        });
        if let Some(first) = valid.first() {
            return first.to_string();
        }
    }
    s(v, "mountpoint").to_string()
}

/// Parses `lsblk -J -b -o NAME,PATH,LABEL,MOUNTPOINT(S),FSTYPE,SIZE,RM,HOTPLUG,TRAN,MODEL,TYPE`.
/// `usage` returns (total, free) for a mount point.
pub fn parse_lsblk(
    json: &str,
    usage: &dyn Fn(&str) -> Option<(u64, u64)>,
    removable: &dyn Fn(&str) -> bool,
) -> Vec<Drive> {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(json) else {
        return vec![];
    };
    let mut out = Vec::new();
    let Some(devs) = val.get("blockdevices").and_then(|d| d.as_array()) else {
        return out;
    };
    struct Ctx<'a> {
        disk: String,
        disk_size: u64,
        model: String,
        external: bool,
        usage: &'a dyn Fn(&str) -> Option<(u64, u64)>,
    }
    fn walk(v: &serde_json::Value, ctx: &Ctx, crypt: &str, out: &mut Vec<Drive>) {
        let name = s(v, "name");
        let fstype = s(v, "fstype");
        let children = v.get("children").and_then(|c| c.as_array());
        let is_luks = fstype == "crypto_LUKS";
        if let Some(ch) = children {
            if !is_luks {
                for c in ch {
                    walk(c, ctx, crypt, out);
                }
                return;
            }
            // Unlocked LUKS: show the cleartext filesystem inside instead.
            let me = if s(v, "path").is_empty() {
                format!("/dev/{}", name)
            } else {
                s(v, "path").to_string()
            };
            for c in ch {
                walk(c, ctx, &me, out);
            }
            return;
        }
        if name.is_empty() || (fstype.is_empty() && !is_luks) || fstype == "swap" {
            return;
        }
        let mount = mountpoint_of(v);
        if mount == "[SWAP]" || mount.starts_with("/boot") || mount == "/nix/store" {
            return;
        }
        let path = if s(v, "path").is_empty() {
            format!("/dev/{}", name)
        } else {
            s(v, "path").to_string()
        };
        let size = v.get("size").and_then(|x| x.as_u64()).unwrap_or(0);
        let mounted = !mount.is_empty();
        let (total, free) = if mounted {
            (ctx.usage)(&mount).unwrap_or((size, 0))
        } else {
            (size, size)
        };
        let used = total.saturating_sub(free);
        let label = s(v, "label");
        let display = if !label.is_empty() {
            Message::raw(label).to_string()
        } else if mount == "/" {
            Message::key(MessageKey::DriveRoot).to_string()
        } else if mounted {
            Message::raw(
                Path::new(&mount)
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_else(|| name.to_string()),
            )
            .to_string()
        } else if !ctx.model.is_empty() {
            Message::raw(format!(
                "{} ({})",
                ctx.model.trim(),
                util::format_size(size)
            ))
            .to_string()
        } else {
            Message::key(MessageKey::DriveVolume)
                .text(util::format_size(size))
                .to_string()
        };
        let pct = if total > 0 && mounted {
            ((used as f64 / total as f64) * 1000.0).round() / 10.0
        } else {
            0.0
        };
        out.push(Drive {
            name: display,
            device: path,
            disk: ctx.disk.clone(),
            disk_size_bytes: ctx.disk_size,
            mount_point: mount,
            is_mounted: mounted,
            is_external: ctx.external,
            is_locked: is_luks,
            is_encrypted: !crypt.is_empty(),
            crypt_device: crypt.to_string(),
            fs_type: fstype.to_string(),
            total_bytes: total,
            used_bytes: used,
            free_bytes: free,
            total_str: util::format_size(total),
            used_str: util::format_size(used),
            free_str: util::format_size(free),
            percent: pct,
            model: ctx.model.clone(),
            provider: "block".to_string(),
            icon: String::new(),
            online: true,
            routes: Vec::new(),
        });
    }
    for d in devs {
        let ty = s(d, "type");
        if ty == "loop" || ty == "rom" && d.get("children").is_none() && s(d, "fstype").is_empty() {
            continue;
        }
        let name = s(d, "name");
        let tran = s(d, "tran").to_lowercase();
        let external = b(d, "rm")
            || b(d, "hotplug")
            || matches!(
                tran.as_str(),
                "usb" | "mmc" | "sdio" | "firewire" | "1394" | "memstick"
            )
            || removable(name);
        let ctx = Ctx {
            disk: if s(d, "path").is_empty() {
                format!("/dev/{}", name)
            } else {
                s(d, "path").to_string()
            },
            disk_size: d
                .get("size")
                .and_then(serde_json::Value::as_u64)
                .unwrap_or(0),
            model: s(d, "model").trim().to_string(),
            external,
            usage,
        };
        walk(d, &ctx, "", &mut out);
    }

    // LVM reports the same logical volume once under every physical volume
    // it spans, always with the same device path. Keep one entry per device
    // so it isn't counted, shown, or disambiguated several times.
    let mut seen_devices = std::collections::HashSet::new();
    out.retain(|d| seen_devices.insert(d.device.clone()));

    // Disambiguate duplicate display names across drives (e.g. btrfs multi-volumes sharing label)
    disambiguate_drive_names(&mut out);

    out
}

fn disambiguate_drive_names(drives: &mut [Drive]) {
    use std::collections::HashMap;
    let mut counts: HashMap<String, usize> = HashMap::new();
    for d in drives.iter() {
        *counts.entry(d.name.clone()).or_insert(0) += 1;
    }

    for d in drives.iter_mut() {
        if counts.get(&d.name).copied().unwrap_or(0) <= 1 {
            continue;
        }
        let suffix = if !d.mount_point.is_empty() {
            d.mount_point.clone()
        } else {
            Path::new(&d.device)
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| d.device.clone())
        };
        match serde_json::from_str::<serde_json::Value>(&d.name).ok() {
            Some(v) if v.get("raw").and_then(|r| r.as_str()).is_some() => {
                let base_name = v.get("raw").and_then(|r| r.as_str()).unwrap_or_default();
                d.name = Message::raw(format!("{} ({})", base_name, suffix)).to_string();
            }
            // Localized names are messages (`{"key":...}`), not text: keep the
            // message intact so QML can still translate it instead of showing
            // its JSON.
            Some(v) if v.get("key").is_some() => {}
            _ => {
                d.name = Message::raw(format!("{} ({})", d.name, suffix)).to_string();
            }
        }
    }
}

/// All drives (runs `lsblk` and checks for MTP/KDE Connect/NectarLink devices; call from a worker thread).
pub fn list() -> Vec<Drive> {
    let mut drives = list_block();
    drives.extend(list_remote());
    drives
}

pub fn list_remote() -> Vec<Drive> {
    let mtp_json = crate::native::list_kmtp_devices_json();
    let mut drives = parse_mtp_devices(&mtp_json);
    drives.extend(adb_drives());
    drives.extend(crate::kdeconnect::to_drives());
    drives.extend(crate::nectarlink::to_drives());
    let mut drives = merge_phones(drives);
    drives.extend(crate::rclone::to_drives());
    drives
}

/// Phones with USB debugging on, browsed like MTP phones.
fn adb_drives() -> Vec<Drive> {
    crate::adb::devices()
        .into_iter()
        .filter_map(|d| {
            let root = crate::adb::root(&d.serial)?;
            Some(Drive {
                name: Message::raw(d.name).to_string(),
                device: root.url(),
                disk: String::new(),
                disk_size_bytes: 0,
                mount_point: String::new(),
                is_mounted: false,
                is_external: true,
                is_locked: false,
                is_encrypted: false,
                crypt_device: String::new(),
                fs_type: "adb".to_string(),
                total_bytes: 0,
                used_bytes: 0,
                free_bytes: 0,
                total_str: String::new(),
                used_str: String::new(),
                free_str: String::new(),
                percent: 0.0,
                model: "USB".to_string(),
                provider: "mtp".to_string(),
                icon: "device-mobile".to_string(),
                online: true,
                routes: vec![("adb".to_string(), d.serial)],
            })
        })
        .collect()
}

/// How a phone entry is reached, as a sendable route (None for MTP, which
/// Loaf only browses).
fn phone_route(d: &Drive) -> Option<(String, String)> {
    match d.provider.as_str() {
        "nectarlink" => Some((
            "nectarlink".into(),
            d.device.trim_start_matches("nectarlink://").to_string(),
        )),
        "kdeconnect" => Some((
            "kdeconnect".into(),
            d.device.trim_start_matches("kdeconnect://").to_string(),
        )),
        _ => d.routes.first().cloned(),
    }
}

/// Lower opens first: a cable beats Wi-Fi, and anything reachable beats
/// a phone that's away.
fn open_rank(d: &Drive) -> u8 {
    let away = if d.online { 0 } else { 10 };
    away + match (d.provider.as_str(), d.fs_type.as_str()) {
        (_, "adb") => 0,
        ("mtp", _) => 1,
        ("nectarlink", _) => 2,
        _ => 3,
    }
}

fn send_rank(d: &Drive) -> u8 {
    let away = if d.online { 0 } else { 10 };
    away + match (d.provider.as_str(), d.fs_type.as_str()) {
        (_, "adb") => 0,
        ("nectarlink", _) => 1,
        _ => 2,
    }
}

/// The same phone reached several ways (USB, NectarLink, KDE Connect)
/// becomes one entry: the best connection to open, with every way to send
/// to it kept in `routes`, best first.
pub fn merge_phones(drives: Vec<Drive>) -> Vec<Drive> {
    fn key(name: &str) -> String {
        name.chars()
            .filter(|c| c.is_alphanumeric())
            .flat_map(char::to_lowercase)
            .collect()
    }
    let is_phone = |d: &Drive| matches!(d.provider.as_str(), "mtp" | "kdeconnect" | "nectarlink");
    let mut out: Vec<Drive> = Vec::new();
    let mut groups: Vec<(String, Vec<Drive>)> = Vec::new();
    for d in drives {
        if !is_phone(&d) {
            out.push(d);
            continue;
        }
        // Names are stored as message JSON ({"raw": "…"}).
        let shown = serde_json::from_str::<serde_json::Value>(&d.name)
            .ok()
            .and_then(|v| v.get("raw").and_then(|r| r.as_str()).map(str::to_string))
            .unwrap_or_else(|| d.name.clone());
        let k = key(&shown);
        match groups.iter_mut().find(|(gk, _)| !k.is_empty() && *gk == k) {
            Some((_, g)) => g.push(d),
            None => groups.push((k, vec![d])),
        }
    }
    for (_, mut group) in groups {
        let mut senders: Vec<&Drive> = group.iter().filter(|d| phone_route(d).is_some()).collect();
        senders.sort_by_key(|d| send_rank(d));
        let routes: Vec<(String, String)> = senders.iter().filter_map(|d| phone_route(d)).collect();
        let online = group.iter().any(|d| d.online);
        group.sort_by_key(open_rank);
        let mut best = group.swap_remove(0);
        best.routes = routes;
        best.online = online;
        out.push(best);
    }
    out
}

pub fn parse_mtp_devices(json: &str) -> Vec<Drive> {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(json) else {
        return vec![];
    };
    let Some(arr) = val.as_array() else {
        return vec![];
    };
    let mut out = Vec::new();
    for item in arr {
        let name = s(item, "name").trim().to_string();
        let url = s(item, "url").to_string();
        let udi = s(item, "udi").to_string();
        let model = s(item, "model").trim().to_string();
        let total = item
            .get("total_bytes")
            .and_then(|v| v.as_u64().or_else(|| v.as_f64().map(|f| f as u64)))
            .unwrap_or(0);
        let free = item
            .get("free_bytes")
            .and_then(|v| v.as_u64().or_else(|| v.as_f64().map(|f| f as u64)))
            .unwrap_or(0);
        let used = total.saturating_sub(free);
        let pct = if total > 0 {
            ((used as f64 / total as f64) * 1000.0).round() / 10.0
        } else {
            0.0
        };

        // A phone is a virtual location, never a guessed local mount path.
        let Some(location) =
            crate::mtp::Location::parse(&url).filter(|loc| loc.is_root() && loc.udi() == udi)
        else {
            continue;
        };
        out.push(Drive {
            name: if !name.is_empty() {
                Message::raw(name).to_string()
            } else {
                Message::key(MessageKey::DriveMtpDevice).to_string()
            },
            device: location.url(),
            disk: String::new(),
            disk_size_bytes: total,
            mount_point: String::new(),
            is_mounted: false,
            is_external: true,
            is_locked: false,
            is_encrypted: false,
            crypt_device: String::new(),
            fs_type: "mtp".to_string(),
            total_bytes: total,
            used_bytes: used,
            free_bytes: free,
            total_str: util::format_size(total),
            used_str: util::format_size(used),
            free_str: util::format_size(free),
            percent: pct,
            model,
            provider: "mtp".to_string(),
            icon: "device-mobile".to_string(),
            online: true,
            routes: Vec::new(),
        });
    }
    out
}

pub fn list_block() -> Vec<Drive> {
    let Some(lsblk) = which("lsblk") else {
        return vec![];
    };
    let out = Command::new(lsblk)
        .args([
            "-J",
            "-b",
            "-o",
            "NAME,PATH,LABEL,MOUNTPOINTS,FSTYPE,SIZE,RM,HOTPLUG,TRAN,MODEL,TYPE",
        ])
        .output();
    let json = match out {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout).to_string(),
        _ => {
            // Older util-linux without MOUNTPOINTS.
            Command::new("lsblk")
                .args([
                    "-J",
                    "-b",
                    "-o",
                    "NAME,PATH,LABEL,MOUNTPOINT,FSTYPE,SIZE,RM,HOTPLUG,TRAN,MODEL,TYPE",
                ])
                .output()
                .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
                .unwrap_or_default()
        }
    };
    parse_lsblk(&json, &|m| statvfs(m), &sysfs_removable)
}

fn parse_flash_targets(json: &str, removable: &dyn Fn(&str) -> bool) -> Vec<FlashTarget> {
    let Ok(value) = serde_json::from_str::<serde_json::Value>(json) else {
        return Vec::new();
    };
    let Some(devices) = value
        .get("blockdevices")
        .and_then(serde_json::Value::as_array)
    else {
        return Vec::new();
    };
    fn has_mounted_descendant(node: &serde_json::Value) -> bool {
        !mountpoint_of(node).is_empty()
            || node
                .get("children")
                .and_then(serde_json::Value::as_array)
                .is_some_and(|children| children.iter().any(has_mounted_descendant))
    }

    devices
        .iter()
        .filter_map(|device| {
            let path = s(device, "path");
            let name = s(device, "name");
            let transport = s(device, "tran").to_lowercase();
            let is_external = b(device, "rm")
                || b(device, "hotplug")
                || matches!(
                    transport.as_str(),
                    "usb" | "mmc" | "sdio" | "firewire" | "1394" | "memstick"
                )
                || removable(name);
            let size = device.get("size").and_then(serde_json::Value::as_u64)?;
            if s(device, "type") != "disk"
                || !path.starts_with("/dev/")
                || !is_external
                || size == 0
            {
                return None;
            }
            let model = s(device, "model").trim().to_string();
            Some(FlashTarget {
                device: path.to_string(),
                name: if model.is_empty() {
                    name.to_string()
                } else {
                    model.clone()
                },
                model,
                size_bytes: size,
                is_mounted: has_mounted_descendant(device),
            })
        })
        .collect()
}

pub fn flash_targets() -> Vec<FlashTarget> {
    let Some(lsblk) = which("lsblk") else {
        return Vec::new();
    };
    let columns = [
        "NAME,PATH,MODEL,SIZE,RM,HOTPLUG,TRAN,TYPE,MOUNTPOINTS",
        "NAME,PATH,MODEL,SIZE,RM,HOTPLUG,TRAN,TYPE,MOUNTPOINT",
    ];
    let json = columns.iter().find_map(|columns| {
        let output = Command::new(&lsblk)
            .args(["--json", "--bytes", "--paths", "--output", columns])
            .output()
            .ok()?;
        output
            .status
            .success()
            .then(|| String::from_utf8_lossy(&output.stdout).to_string())
    });
    json.map(|json| parse_flash_targets(&json, &sysfs_removable))
        .unwrap_or_default()
}

fn udisks(args: &[&str], stdin: Option<&[u8]>) -> Result<String, String> {
    let device = args
        .windows(2)
        .find(|pair| pair[0] == "-b")
        .map(|pair| pair[1])
        .unwrap_or("");
    if !device.starts_with("/dev/") {
        return Err(Message::key(MessageKey::DriveErrorBlockOnly).to_string());
    }
    let bin = which("udisksctl")
        .ok_or_else(|| Message::key(MessageKey::DriveErrorUdisksMissing).to_string())?;
    let mut cmd = Command::new(bin);
    cmd.args(args);
    let (ok, out, err) = util::run_capture(cmd, stdin);
    if ok {
        Ok(out)
    } else {
        Err(err
            .lines()
            .last()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .map(|l| Message::raw(l).to_string())
            .unwrap_or_else(|| Message::key(MessageKey::DriveErrorUdisksFailed).to_string()))
    }
}

pub fn mount(device: &str) -> Result<String, String> {
    udisks(&["mount", "-b", device], None)?;
    // Resolve from the filesystem model: udisksctl's human-readable output
    // can be localized and is not a reliable navigation target.
    list_block()
        .into_iter()
        .find(|d| d.device == device && d.is_mounted)
        .map(|d| d.mount_point)
        .ok_or_else(|| Message::key(MessageKey::DriveErrorNoMountpoint).to_string())
}

pub fn unmount(device: &str) -> Result<(), String> {
    udisks(&["unmount", "-b", device], None).map(|_| ())
}

/// Unmounts every mounted partition of `disk` and powers it off so it can
/// be unplugged safely.
pub fn eject(disk: &str, drives: &[Drive]) -> Result<(), String> {
    for d in drives.iter().filter(|d| d.disk == disk && d.is_mounted) {
        unmount(&d.device)?;
    }
    for d in drives.iter().filter(|d| d.disk == disk && d.is_encrypted) {
        lock(&d.crypt_device)?;
    }
    crate::fsops::sync_filesystem(Path::new("/")).map_err(|e| e.to_string())?;
    udisks(&["power-off", "-b", disk], None).map(|_| ())
}

/// Unlocks a LUKS device with `passphrase` (sent on stdin) and returns the
/// cleartext device path.
pub fn unlock(device: &str, passphrase: &str) -> Result<String, String> {
    let out = udisks(
        &["unlock", "-b", device, "--key-file", "/dev/stdin"],
        Some(passphrase.as_bytes()),
    )?;
    // "Unlocked /dev/sdb1 as /dev/dm-3."
    Ok(out
        .trim()
        .rsplit(" as ")
        .next()
        .unwrap_or("")
        .trim_end_matches('.')
        .to_string())
}

pub fn lock(device: &str) -> Result<(), String> {
    udisks(&["lock", "-b", device], None).map(|_| ())
}

/// UDisks object path for a block device ("/dev/dm-0" -> ".../dm_2d0").
pub fn udisks_object(device: &str) -> String {
    let base = Path::new(device)
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let mut esc = String::new();
    for c in base.bytes() {
        if c.is_ascii_alphanumeric() {
            esc.push(c as char);
        } else {
            esc.push_str(&format!("_{:02x}", c));
        }
    }
    format!("/org/freedesktop/UDisks2/block_devices/{}", esc)
}

/// Sets a filesystem label through UDisks (polkit asks for permission when
/// needed); works for ext*, FAT, exFAT, NTFS, btrfs, xfs...
pub fn set_label(device: &str, label: &str) -> Result<(), String> {
    if !device.starts_with("/dev/") {
        return Err(Message::key(MessageKey::DriveErrorRenameBlockOnly).to_string());
    }
    let gdbus = which("gdbus")
        .ok_or_else(|| Message::key(MessageKey::DriveErrorGdbusMissing).to_string())?;
    let mut cmd = Command::new(gdbus);
    cmd.args([
        "call",
        "--system",
        "--dest",
        "org.freedesktop.UDisks2",
        "--object-path",
        &udisks_object(device),
        "--method",
        "org.freedesktop.UDisks2.Filesystem.SetLabel",
    ])
    .arg(format!(
        "'{}'",
        label.replace('\\', "\\\\").replace('\'', "\\'")
    ))
    .arg("{}");
    let (ok, _, err) = util::run_capture(cmd, None);
    if ok {
        Ok(())
    } else {
        Err(err
            .trim()
            .lines()
            .last()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .map(|l| Message::raw(l).to_string())
            .unwrap_or_else(|| Message::key(MessageKey::DriveErrorRenameFailed).to_string()))
    }
}

const FORMAT_FILESYSTEMS: &[(&str, &str, usize, &[&str])] = &[
    ("ext4", "ext4", 16, &["mkfs.ext4"]),
    ("btrfs", "Btrfs", 255, &["mkfs.btrfs"]),
    ("xfs", "XFS", 12, &["mkfs.xfs"]),
    ("f2fs", "F2FS", 16, &["mkfs.f2fs"]),
    ("vfat", "FAT32", 11, &["mkfs.vfat", "mkfs.fat"]),
    ("exfat", "exFAT", 11, &["mkfs.exfat"]),
    ("ntfs", "NTFS", 32, &["mkfs.ntfs", "mkfs.ntfs3"]),
];

pub fn format_filesystems() -> Vec<serde_json::Value> {
    FORMAT_FILESYSTEMS
        .iter()
        .filter(|(_, _, _, tools)| tools.iter().any(|tool| which(tool).is_some()))
        .map(|(id, label, max_label, _)| {
            serde_json::json!({
                "id": id,
                "label": label,
                "max_label": max_label
            })
        })
        .collect()
}

fn parse_udisks_dbus_result(json: &str) -> Result<serde_json::Value, String> {
    let val: serde_json::Value = serde_json::from_str(json)
        .map_err(|_| Message::key(MessageKey::DriveErrorUdisksFailed).to_string())?;
    if val.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        return Ok(val);
    }
    if val.get("cancelled").and_then(|v| v.as_bool()) == Some(true) {
        return Err("Operation cancelled".to_string());
    }
    if val.get("missing").and_then(|v| v.as_bool()) == Some(true) {
        return Err(Message::key(MessageKey::DriveErrorUdisksMissing).to_string());
    }
    let detail = val
        .get("error")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    Err(detail
        .map(str::to_string)
        .unwrap_or_else(|| Message::key(MessageKey::DriveErrorUdisksFailed).to_string()))
}

fn run_with_udisks_job_monitor<T: Send>(
    device: &str,
    mon: &dyn Monitor,
    work: impl FnOnce() -> T + Send,
) -> T {
    let done = Arc::new(AtomicBool::new(false));
    let done_bg = Arc::clone(&done);
    let dev = device.to_string();
    let cancel_flag = Arc::new(AtomicBool::new(false));
    let cancel_bg = Arc::clone(&cancel_flag);
    // Poll UDisks2 active job progress on a helper thread so cancel requests can
    // abort long zero-erase / LUKS formats via org.freedesktop.UDisks2.Job.Cancel.
    let watcher = std::thread::spawn(move || {
        let mut last_job = String::new();
        while !done_bg.load(Ordering::Relaxed) {
            if cancel_bg.load(Ordering::Relaxed) && !last_job.is_empty() {
                let _ = crate::native::udisks_cancel_job_json(&last_job);
                break;
            }
            let raw = crate::native::udisks_active_job_json(&dev);
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) {
                if let Some(path) = val.get("path").and_then(|v| v.as_str()) {
                    last_job = path.to_string();
                }
            }
            std::thread::sleep(std::time::Duration::from_millis(250));
        }
    });

    // Run `work` on its own thread while forwarding Monitor cancellation and
    // job progress updates cleanly back to `mon`.
    let dev_progress = device.to_string();
    let done_prog = Arc::clone(&done);
    let result = std::thread::scope(|scope| {
        let handle = scope.spawn(work);
        let mut last_units: u64 = 0;
        let mut cancel_sent = false;
        while !handle.is_finished() {
            if mon.cancelled() && !cancel_sent {
                cancel_sent = true;
                cancel_flag.store(true, Ordering::Relaxed);
                let raw = crate::native::udisks_active_job_json(&dev_progress);
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) {
                    if let Some(path) = val.get("path").and_then(|v| v.as_str()) {
                        let _ = crate::native::udisks_cancel_job_json(path);
                    }
                }
            } else {
                let raw = crate::native::udisks_active_job_json(&dev_progress);
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) {
                    if val
                        .get("progress_valid")
                        .and_then(|v| v.as_bool())
                        .unwrap_or(false)
                    {
                        let pct = val
                            .get("progress")
                            .and_then(|v| v.as_f64())
                            .unwrap_or(0.0)
                            .clamp(0.0, 1.0);
                        let units = (pct * 1000.0).round() as u64;
                        if units > last_units {
                            mon.advance(units - last_units, Path::new(&dev_progress));
                            last_units = units;
                        }
                    }
                }
            }
            std::thread::sleep(std::time::Duration::from_millis(200));
        }
        done_prog.store(true, Ordering::Relaxed);
        handle.join().expect("udisks format worker panicked")
    });
    let _ = watcher.join();
    result
}

/// Resolves formatting target, mapping unlocked LUKS cleartext devices (`/dev/dm-*`)
/// back to their underlying LUKS backing partition (`/dev/sdX1`) when formatting a partition.
pub fn resolve_format_target<'a>(
    device: &'a str,
    disk: &'a str,
    crypt_device: &'a str,
    whole_disk: bool,
) -> &'a str {
    if whole_disk && disk.starts_with("/dev/") {
        return disk;
    }
    if !whole_disk && crypt_device.starts_with("/dev/") {
        return crypt_device;
    }
    device
}

fn lsblk_tree(target: &str) -> Result<serde_json::Value, String> {
    let lsblk = which("lsblk").ok_or_else(|| "lsblk is required to format drives".to_string())?;
    for columns in [
        "NAME,PATH,TYPE,FSTYPE,MOUNTPOINTS,SIZE",
        "NAME,PATH,TYPE,FSTYPE,MOUNTPOINT,SIZE",
    ] {
        let output = Command::new(&lsblk)
            .args(["-J", "-b", "--paths", "--output", columns, "--", target])
            .output()
            .map_err(|error| format!("Could not inspect the drive: {error}"))?;
        if !output.status.success() {
            continue;
        }
        let value = serde_json::from_slice::<serde_json::Value>(&output.stdout)
            .map_err(|error| format!("Could not inspect the drive: {error}"))?;
        if value
            .get("blockdevices")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|devices| !devices.is_empty())
        {
            return Ok(value);
        }
    }
    Err("Could not inspect the drive".to_string())
}

fn collect_block_tree(
    node: &serde_json::Value,
    paths: &mut Vec<String>,
    mounts: &mut Vec<(String, String)>,
    crypts: &mut Vec<String>,
) {
    let path = s(node, "path").to_string();
    if path.starts_with("/dev/") {
        paths.push(path.clone());
    }
    let mount = mountpoint_of(node);
    if mount != "[SWAP]" && !mount.is_empty() && path.starts_with("/dev/") {
        mounts.push((path.clone(), mount));
    }
    if s(node, "fstype") == "crypto_LUKS" && !path.is_empty() {
        let unlocked = node
            .get("children")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|children| children.iter().any(|child| s(child, "type") == "crypt"));
        if unlocked {
            crypts.push(path);
        }
    }
    if let Some(children) = node.get("children").and_then(serde_json::Value::as_array) {
        for child in children {
            collect_block_tree(child, paths, mounts, crypts);
        }
    }
}

fn active_swaps() -> Vec<String> {
    std::fs::read_to_string("/proc/swaps")
        .map(|text| {
            text.lines()
                .skip(1)
                .filter_map(|line| line.split_whitespace().next())
                .filter(|path| path.starts_with("/dev/"))
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

fn critical_mount(mount: &str) -> bool {
    matches!(
        mount,
        "/" | "/boot"
            | "/boot/efi"
            | "/efi"
            | "/usr"
            | "/var"
            | "/etc"
            | "/opt"
            | "/srv"
            | "/root"
            | "/home"
            | "/nix"
            | "/gnu"
            | "/snap"
    ) || mount.starts_with("/boot/")
        || mount.starts_with("/usr/")
        || mount.starts_with("/var/")
        || mount.starts_with("/etc/")
        || mount.starts_with("/nix/")
        || mount.starts_with("/gnu/")
        || mount.starts_with("/snap/")
}

fn format_partition(
    device: &str,
    filesystem: &str,
    label: &str,
    erase: bool,
    encrypt_passphrase: &str,
    mon: &dyn Monitor,
) -> Result<String, String> {
    let json = run_with_udisks_job_monitor(device, mon, || {
        crate::native::udisks_format_block_json(
            device,
            filesystem,
            label,
            erase,
            true,
            encrypt_passphrase,
        )
    });
    parse_udisks_dbus_result(&json)?;
    Ok(device.to_string())
}

#[allow(clippy::too_many_arguments)]
fn format_disk(
    disk: &str,
    table: &str,
    filesystem: &str,
    label: &str,
    erase: bool,
    size_bytes: u64,
    encrypt_passphrase: &str,
    mon: &dyn Monitor,
) -> Result<String, String> {
    let table_json = run_with_udisks_job_monitor(disk, mon, || {
        crate::native::udisks_format_block_json(disk, table, "", erase, false, "")
    });
    parse_udisks_dbus_result(&table_json)?;
    if mon.cancelled() {
        return Err("Operation cancelled".to_string());
    }
    let partition_name = if label.is_empty() {
        "Loaf".to_string()
    } else {
        label.chars().take(36).collect()
    };
    let size = if size_bytes == 0 {
        0
    } else {
        size_bytes.max(1024 * 1024)
    };
    let part_json = run_with_udisks_job_monitor(disk, mon, || {
        crate::native::udisks_create_partition_and_format_json(
            disk,
            1048576,
            size,
            &partition_name,
            filesystem,
            label,
            encrypt_passphrase,
        )
    });
    let val = parse_udisks_dbus_result(&part_json)?;
    Ok(val
        .get("partition_device")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string())
}

pub struct FormatRequest<'a> {
    pub device: &'a str,
    pub disk: &'a str,
    pub crypt_device: &'a str,
    pub whole_disk: bool,
    pub filesystem: &'a str,
    pub label: &'a str,
    pub table: &'a str,
    pub erase: bool,
    pub size_bytes: u64,
    pub encrypt_passphrase: &'a str,
    pub auto_remount: bool,
}

#[derive(Clone, Debug, Default)]
pub struct FormatOutcome {
    pub device: String,
    pub mount_point: String,
}

pub fn format(request: FormatRequest<'_>) -> Result<FormatOutcome, String> {
    format_with_monitor(request, &crate::fsops::Silent)
}

pub fn format_with_monitor(
    request: FormatRequest<'_>,
    mon: &dyn Monitor,
) -> Result<FormatOutcome, String> {
    let FormatRequest {
        device,
        disk,
        crypt_device,
        whole_disk,
        filesystem,
        label,
        table,
        erase,
        size_bytes,
        encrypt_passphrase,
        auto_remount,
    } = request;
    let Some((_, _, max_label, _)) = FORMAT_FILESYSTEMS.iter().find(|(id, ..)| *id == filesystem)
    else {
        return Err("Choose a supported filesystem".to_string());
    };
    let label = label.trim();
    if label.len() > *max_label {
        return Err(format!(
            "The {filesystem} label can be at most {max_label} characters"
        ));
    }
    if label.chars().any(char::is_control) {
        return Err("The drive label contains unsupported characters".to_string());
    }
    let requested = resolve_format_target(device, disk, crypt_device, whole_disk);
    if !requested.starts_with("/dev/") {
        return Err("Only local block devices can be formatted".to_string());
    }
    let tree = lsblk_tree(requested)?;
    let root = tree
        .get("blockdevices")
        .and_then(serde_json::Value::as_array)
        .and_then(|devices| devices.first())
        .ok_or_else(|| "The selected drive is no longer available".to_string())?;
    let whole = s(root, "type") == "disk";
    let size = root
        .get("size")
        .and_then(serde_json::Value::as_u64)
        .unwrap_or(0);
    if size == 0 {
        return Err("Could not determine the drive capacity".to_string());
    }
    if whole && size < 2 * 1024 * 1024 {
        return Err("The drive is too small to partition".to_string());
    }
    let target = s(root, "path").to_string();
    let mut paths = Vec::new();
    let mut mounts = Vec::new();
    let mut crypts = Vec::new();
    collect_block_tree(root, &mut paths, &mut mounts, &mut crypts);
    let system_paths = block_ancestors(&mounted_source(Path::new("/"))?)?;
    let parent_disk = if disk.starts_with("/dev/") {
        disk
    } else {
        target.as_str()
    };
    if system_paths
        .iter()
        .any(|path| path == &target || path == parent_disk)
    {
        return Err("The running system is on this drive".to_string());
    }
    if let Some((_, mount)) = mounts.iter().find(|(_, mount)| critical_mount(mount)) {
        return Err(format!(
            "The drive is in use at {mount}. Unmount system drives before formatting them"
        ));
    }
    let swaps = active_swaps();
    if paths
        .iter()
        .any(|path| swaps.iter().any(|swap| swap == path))
    {
        return Err("Turn off swap on this drive before formatting it".to_string());
    }
    mounts.sort_by(|a, b| a.0.cmp(&b.0));
    mounts.dedup_by(|a, b| a.0 == b.0);
    for (path, mount_path) in &mounts {
        unmount(path).map_err(|error| format!("Could not unmount {mount_path}: {error}"))?;
    }
    for crypto in &crypts {
        let _ = lock(crypto);
    }
    let formatted_dev = if whole {
        let table = if table == "dos" { "dos" } else { "gpt" };
        format_disk(
            &target,
            table,
            filesystem,
            label,
            erase,
            size_bytes,
            encrypt_passphrase,
            mon,
        )?
    } else {
        format_partition(&target, filesystem, label, erase, encrypt_passphrase, mon)?
    };

    let mut mount_point = String::new();
    if auto_remount && !formatted_dev.is_empty() && !mon.cancelled() {
        let mount_dev = if !encrypt_passphrase.is_empty() {
            unlock(&formatted_dev, encrypt_passphrase).unwrap_or_default()
        } else {
            formatted_dev.clone()
        };
        if !mount_dev.is_empty() {
            mount_point = mount(&mount_dev).unwrap_or_default();
        }
    }
    Ok(FormatOutcome {
        device: if formatted_dev.is_empty() {
            target
        } else {
            formatted_dev
        },
        mount_point,
    })
}

fn flash_disk_info(
    json: &str,
    target: &str,
    removable: &dyn Fn(&str) -> bool,
) -> Result<(u64, Vec<String>), String> {
    if !target.starts_with("/dev/") {
        return Err("Choose a local USB drive".to_string());
    }
    let value: serde_json::Value =
        serde_json::from_str(json).map_err(|error| format!("Could not read disk list: {error}"))?;
    let disks = value
        .get("blockdevices")
        .and_then(serde_json::Value::as_array)
        .ok_or_else(|| "Could not read disk list".to_string())?;
    let disk = disks
        .iter()
        .find(|disk| s(disk, "path") == target && s(disk, "type") == "disk")
        .ok_or_else(|| "The selected whole disk is no longer available".to_string())?;
    let name = s(disk, "name");
    let external = b(disk, "rm")
        || b(disk, "hotplug")
        || matches!(
            s(disk, "tran").to_lowercase().as_str(),
            "usb" | "mmc" | "sdio" | "firewire" | "1394" | "memstick"
        )
        || removable(name);
    if !external {
        return Err("Only removable USB drives can be flashed".to_string());
    }

    fn mounted_descendants(node: &serde_json::Value, out: &mut Vec<String>) {
        if !mountpoint_of(node).is_empty() {
            let path = s(node, "path");
            if !path.is_empty() && path.starts_with("/dev/") {
                out.push(path.to_string());
            }
        }
        if let Some(children) = node.get("children").and_then(serde_json::Value::as_array) {
            for child in children {
                mounted_descendants(child, out);
            }
        }
    }

    let size = disk
        .get("size")
        .and_then(serde_json::Value::as_u64)
        .filter(|size| *size > 0)
        .ok_or_else(|| "Could not determine the USB drive capacity".to_string())?;
    let mut mounted = Vec::new();
    mounted_descendants(disk, &mut mounted);
    Ok((size, mounted))
}

fn block_ancestors(source: &str) -> Result<Vec<String>, String> {
    let source = source.split('[').next().unwrap_or(source).trim();
    if !source.starts_with("/dev/") {
        return Ok(Vec::new());
    }
    let lsblk = which("lsblk")
        .ok_or_else(|| "lsblk is required to verify the selected drive".to_string())?;
    let output = Command::new(lsblk)
        .args([
            "--inverse",
            "--noheadings",
            "--paths",
            "--output",
            "PATH",
            "--",
            source,
        ])
        .output()
        .map_err(|error| format!("Could not verify the selected drive: {error}"))?;
    if !output.status.success() {
        return Err("Could not verify the selected drive's system-disk safety".to_string());
    }
    let paths = String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(str::trim)
        .filter(|path| path.starts_with("/dev/"))
        .map(str::to_string)
        .collect::<Vec<_>>();
    if paths.is_empty() {
        return Err("Could not verify the selected drive's system-disk safety".to_string());
    }
    Ok(paths)
}

fn mounted_source(path: &Path) -> Result<String, String> {
    let findmnt = which("findmnt")
        .ok_or_else(|| "findmnt is required to verify the selected drive".to_string())?;
    let output = Command::new(findmnt)
        .args([
            "--evaluate",
            "--noheadings",
            "--output",
            "SOURCE",
            "--target",
        ])
        .arg(path)
        .output()
        .map_err(|error| format!("Could not verify the selected drive: {error}"))?;
    if !output.status.success() {
        return Err("Could not verify the selected drive's system-disk safety".to_string());
    }
    let source = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if source.is_empty() {
        return Err("Could not verify the selected drive's system-disk safety".to_string());
    }
    Ok(source)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FlashCompression {
    None,
    Gzip,
    Xz,
    Zstd,
    Bzip2,
}

impl FlashCompression {
    pub fn tool_name(self) -> Option<&'static str> {
        match self {
            Self::None => None,
            Self::Gzip => Some("gzip"),
            Self::Xz => Some("xz"),
            Self::Zstd => Some("zstd"),
            Self::Bzip2 => Some("bzip2"),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FlashImageSpec {
    pub compression: FlashCompression,
}

/// Classifies supported raw and compressed disk images.
pub fn classify_flash_image(path: &Path) -> Result<FlashImageSpec, String> {
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let (inner, compression) = if let Some(stem) = name.strip_suffix(".gz") {
        (stem, FlashCompression::Gzip)
    } else if let Some(stem) = name.strip_suffix(".xz") {
        (stem, FlashCompression::Xz)
    } else if let Some(stem) = name.strip_suffix(".zst") {
        (stem, FlashCompression::Zstd)
    } else if let Some(stem) = name.strip_suffix(".bz2") {
        (stem, FlashCompression::Bzip2)
    } else {
        (name.as_str(), FlashCompression::None)
    };
    let ext = inner.rsplit_once('.').map(|(_, e)| e).unwrap_or("");
    if !matches!(ext, "iso" | "img" | "raw" | "wic" | "hddimg" | "bin") {
        return Err(
            "Choose an ISO, IMG, RAW, WIC, HDDIMG, or BIN disk image (optionally .gz, .xz, .zst, or .bz2)"
                .to_string(),
        );
    }
    Ok(FlashImageSpec { compression })
}

/// Compact FIPS 180-4 SHA-256 implementation for streaming image verification
/// without adding an external crate dependency.
#[derive(Clone)]
struct Sha256 {
    state: [u32; 8],
    buf: [u8; 64],
    buf_len: usize,
    total_len: u64,
}

impl Sha256 {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];

    fn new() -> Self {
        Self {
            state: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
                0x5be0cd19,
            ],
            buf: [0; 64],
            buf_len: 0,
            total_len: 0,
        }
    }

    fn compress(state: &mut [u32; 8], block: &[u8; 64]) {
        let mut w = [0u32; 64];
        for (i, chunk) in block.as_chunks::<4>().0.iter().enumerate() {
            w[i] = u32::from_be_bytes(*chunk);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = *state;
        for (&k, &wi) in Self::K.iter().zip(w.iter()) {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(k)
                .wrapping_add(wi);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        for (s, v) in state.iter_mut().zip([a, b, c, d, e, f, g, h]) {
            *s = s.wrapping_add(v);
        }
    }

    fn update(&mut self, mut data: &[u8]) {
        self.total_len = self.total_len.wrapping_add(data.len() as u64);
        if self.buf_len > 0 {
            let take = (64 - self.buf_len).min(data.len());
            self.buf[self.buf_len..self.buf_len + take].copy_from_slice(&data[..take]);
            self.buf_len += take;
            data = &data[take..];
            if self.buf_len == 64 {
                let block = self.buf;
                Self::compress(&mut self.state, &block);
                self.buf_len = 0;
            }
        }
        let (blocks, rem) = data.as_chunks::<64>();
        for block in blocks {
            Self::compress(&mut self.state, block);
        }
        if !rem.is_empty() {
            self.buf[..rem.len()].copy_from_slice(rem);
            self.buf_len = rem.len();
        }
    }

    fn finalize(mut self) -> [u8; 32] {
        let bit_len = self.total_len.wrapping_mul(8);
        self.buf[self.buf_len] = 0x80;
        self.buf_len += 1;
        if self.buf_len > 56 {
            self.buf[self.buf_len..64].fill(0);
            let block = self.buf;
            Self::compress(&mut self.state, &block);
            self.buf_len = 0;
        }
        self.buf[self.buf_len..56].fill(0);
        self.buf[56..64].copy_from_slice(&bit_len.to_be_bytes());
        let block = self.buf;
        Self::compress(&mut self.state, &block);
        let mut out = [0u8; 32];
        for (i, word) in self.state.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
        }
        out
    }
}

enum FlashReader {
    Raw(std::fs::File),
    Decompress {
        child: Child,
        stdout: std::process::ChildStdout,
    },
}

impl FlashReader {
    fn open(image: &Path, compression: FlashCompression) -> Result<Self, String> {
        match compression {
            FlashCompression::None => {
                let file = std::fs::File::open(image)
                    .map_err(|e| format!("Could not open the disk image: {e}"))?;
                unsafe {
                    libc::posix_fadvise(file.as_raw_fd(), 0, 0, libc::POSIX_FADV_SEQUENTIAL);
                }
                Ok(Self::Raw(file))
            }
            comp => {
                let tool = comp.tool_name().unwrap_or("");
                let bin = which(tool)
                    .ok_or_else(|| format!("{tool} is required to decompress this disk image"))?;
                let mut cmd = Command::new(bin);
                cmd.arg("-dc");
                if comp == FlashCompression::Zstd {
                    cmd.arg("--no-progress");
                }
                cmd.arg("--")
                    .arg(image)
                    .stdout(Stdio::piped())
                    .stderr(Stdio::piped());
                let mut child = cmd
                    .spawn()
                    .map_err(|e| format!("Could not start {tool}: {e}"))?;
                let stdout = child
                    .stdout
                    .take()
                    .ok_or_else(|| format!("Could not read output from {tool}"))?;
                Ok(Self::Decompress { child, stdout })
            }
        }
    }

    fn read_chunk(&mut self, buf: &mut [u8]) -> Result<usize, String> {
        match self {
            Self::Raw(f) => f
                .read(buf)
                .map_err(|e| format!("Could not read disk image: {e}")),
            Self::Decompress { stdout, .. } => stdout
                .read(buf)
                .map_err(|e| format!("Could not decompress disk image: {e}")),
        }
    }

    fn finish(self) -> Result<(), String> {
        match self {
            Self::Raw(_) => Ok(()),
            Self::Decompress { child, stdout } => {
                drop(stdout);
                let out = child
                    .wait_with_output()
                    .map_err(|e| format!("Decompression failed: {e}"))?;
                if out.status.success() {
                    Ok(())
                } else {
                    let detail = String::from_utf8_lossy(&out.stderr).trim().to_string();
                    Err(if detail.is_empty() {
                        "Decompression failed".to_string()
                    } else {
                        detail
                    })
                }
            }
        }
    }

    fn abort(self) {
        if let Self::Decompress { mut child, stdout } = self {
            drop(stdout);
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FlashSummary {
    pub bytes_written: u64,
    pub verified: bool,
    pub sha256: [u8; 32],
}

const FLASH_CHUNK_BYTES: usize = 1024 * 1024;
const FLASH_SYNC_INTERVAL: u64 = 4 * 1024 * 1024;

fn fdatasync_file(file: &std::fs::File) -> Result<(), String> {
    let rc = unsafe { libc::fdatasync(file.as_raw_fd()) };
    if rc == 0 {
        Ok(())
    } else {
        Err(format!(
            "Failed to flush data to USB drive: {}",
            std::io::Error::last_os_error()
        ))
    }
}

fn stream_flash_to_file(
    mut reader: FlashReader,
    dest: &mut std::fs::File,
    capacity: u64,
    verify: bool,
    label: &Path,
    mon: &dyn Monitor,
) -> Result<FlashSummary, String> {
    let mut buf = vec![0u8; FLASH_CHUNK_BYTES];
    let mut hasher = Sha256::new();
    let mut written: u64 = 0;
    let mut since_sync: u64 = 0;

    loop {
        if mon.cancelled() {
            reader.abort();
            return Err("Flashing cancelled".to_string());
        }
        let n = match reader.read_chunk(&mut buf) {
            Ok(n) => n,
            Err(e) => {
                reader.abort();
                return Err(e);
            }
        };
        if n == 0 {
            break;
        }
        if written.saturating_add(n as u64) > capacity {
            reader.abort();
            return Err("The decompressed image is larger than the selected USB drive".to_string());
        }
        if let Err(e) = dest.write_all(&buf[..n]) {
            reader.abort();
            return Err(format!("Failed writing to USB drive: {e}"));
        }
        if verify {
            hasher.update(&buf[..n]);
        }
        written += n as u64;
        since_sync += n as u64;
        if since_sync >= FLASH_SYNC_INTERVAL {
            if let Err(e) = fdatasync_file(dest) {
                reader.abort();
                return Err(e);
            }
            since_sync = 0;
        }
        mon.advance(n as u64, label);
    }

    reader.finish()?;
    if written == 0 {
        return Err("The disk image is empty".to_string());
    }
    fdatasync_file(dest)?;

    let expected_hash = hasher.finalize();
    if verify {
        let verify_label = Path::new("Verifying written image");
        unsafe {
            libc::posix_fadvise(
                dest.as_raw_fd(),
                0,
                written as libc::off_t,
                libc::POSIX_FADV_DONTNEED,
            );
        }
        dest.seek(SeekFrom::Start(0))
            .map_err(|e| format!("Could not rewind USB drive for verification: {e}"))?;
        let mut verify_hasher = Sha256::new();
        let mut remaining = written;
        while remaining > 0 {
            if mon.cancelled() {
                return Err("Flashing cancelled".to_string());
            }
            let want = (remaining as usize).min(buf.len());
            let n = dest
                .read(&mut buf[..want])
                .map_err(|e| format!("Verification read failed: {e}"))?;
            if n == 0 {
                return Err("Verification failed: unexpected end of USB drive".to_string());
            }
            verify_hasher.update(&buf[..n]);
            remaining -= n as u64;
            mon.advance(n as u64, verify_label);
        }
        let actual_hash = verify_hasher.finalize();
        if actual_hash != expected_hash {
            return Err(
                "Verification failed: data read back from the USB drive did not match the image"
                    .to_string(),
            );
        }
    }

    Ok(FlashSummary {
        bytes_written: written,
        verified: verify,
        sha256: expected_hash,
    })
}

pub fn flash_image(image: &Path, target: &str) -> Result<(), String> {
    flash_image_with_options(image, target, true, false, &crate::fsops::Silent).map(|_| ())
}

pub fn flash_image_with_options(
    image: &Path,
    target: &str,
    verify: bool,
    auto_eject: bool,
    mon: &dyn Monitor,
) -> Result<FlashSummary, String> {
    let spec = classify_flash_image(image)?;
    let image = std::fs::canonicalize(image)
        .map_err(|error| format!("Could not open the disk image: {error}"))?;
    let metadata = std::fs::metadata(&image)
        .map_err(|error| format!("Could not inspect the disk image: {error}"))?;
    if !metadata.is_file() || metadata.len() == 0 {
        return Err("The disk image must be a non-empty regular file".to_string());
    }

    let lsblk = which("lsblk").ok_or_else(|| "lsblk is required to find USB drives".to_string())?;
    let listing = Command::new(lsblk)
        .args([
            "--json",
            "--bytes",
            "--paths",
            "--output",
            "NAME,PATH,MODEL,SIZE,RM,HOTPLUG,TRAN,TYPE,MOUNTPOINTS",
        ])
        .output()
        .map_err(|error| format!("Could not list USB drives: {error}"))?;
    if !listing.status.success() {
        return Err("Could not list USB drives".to_string());
    }
    let (capacity, mounted) = flash_disk_info(
        &String::from_utf8_lossy(&listing.stdout),
        target,
        &sysfs_removable,
    )?;
    if spec.compression == FlashCompression::None && metadata.len() > capacity {
        return Err("The disk image is larger than the selected USB drive".to_string());
    }

    let root_source = mounted_source(Path::new("/"))?;
    if block_ancestors(&root_source)?
        .iter()
        .any(|path| path == target)
    {
        return Err("The selected drive contains the system's running root filesystem".to_string());
    }
    let image_source = mounted_source(&image)?;
    if block_ancestors(&image_source)?
        .iter()
        .any(|path| path == target)
    {
        return Err("Move the image off the USB drive before flashing it".to_string());
    }

    for partition in mounted {
        unmount(&partition)?;
    }
    if mon.cancelled() {
        return Err("Flashing cancelled".to_string());
    }

    // Request a Polkit-authenticated exclusive descriptor via UDisks2 Block.OpenDevice.
    let open_json = crate::native::udisks_open_device_json(target, "rw", libc::O_EXCL);
    let open_val = parse_udisks_dbus_result(&open_json)?;
    let raw_fd = open_val
        .get("fd")
        .and_then(|v| v.as_i64())
        .map(|v| v as i32)
        .filter(|fd| *fd >= 0)
        .ok_or_else(|| "UDisks2 did not return a valid block device descriptor".to_string())?;
    let owned_fd = unsafe { OwnedFd::from_raw_fd(raw_fd) };
    let mut dest_file = std::fs::File::from(owned_fd);

    let reader = FlashReader::open(&image, spec.compression)?;
    let summary = stream_flash_to_file(reader, &mut dest_file, capacity, verify, &image, mon)?;
    drop(dest_file);

    if auto_eject && !mon.cancelled() {
        let _ = crate::fsops::sync_filesystem(Path::new("/"));
        let _ = udisks(&["power-off", "-b", target], None);
    }
    Ok(summary)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{"blockdevices":[
      {"name":"nvme0n1","path":"/dev/nvme0n1","label":null,"mountpoints":[null],"fstype":null,"size":512110190592,"rm":false,"hotplug":false,"tran":"nvme","model":"Samsung SSD","type":"disk","children":[
        {"name":"nvme0n1p1","path":"/dev/nvme0n1p1","label":null,"mountpoints":["/boot/efi"],"fstype":"vfat","size":629145600,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
        {"name":"nvme0n1p2","path":"/dev/nvme0n1p2","label":"fedora","mountpoints":["/home","/"],"fstype":"btrfs","size":500000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
        {"name":"nvme0n1p3","path":"/dev/nvme0n1p3","label":null,"mountpoints":["[SWAP]"],"fstype":"swap","size":8000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"}
      ]},
      {"name":"sdb","path":"/dev/sdb","label":null,"mountpoints":[null],"fstype":null,"size":32000000000,"rm":true,"hotplug":true,"tran":"usb","model":"SanDisk ","type":"disk","children":[
        {"name":"sdb1","path":"/dev/sdb1","label":"STICK","mountpoints":[null],"fstype":"exfat","size":32000000000,"rm":true,"hotplug":true,"tran":null,"model":null,"type":"part"}
      ]},
      {"name":"sdc","path":"/dev/sdc","label":null,"mountpoints":[null],"fstype":null,"size":64000000000,"rm":true,"hotplug":true,"tran":"usb","model":"Vault","type":"disk","children":[
        {"name":"sdc1","path":"/dev/sdc1","label":null,"mountpoints":[null],"fstype":"crypto_LUKS","size":64000000000,"rm":true,"hotplug":true,"tran":null,"model":null,"type":"part"}
      ]},
      {"name":"loop0","path":"/dev/loop0","fstype":"squashfs","mountpoints":["/snap/x"],"size":1,"type":"loop"}
    ]}"#;

    #[test]
    fn parses_drives() {
        let d = parse_lsblk(
            SAMPLE,
            &|m| if m == "/" { Some((1000, 250)) } else { None },
            &|_| false,
        );
        let names: Vec<_> = d.iter().map(|x| x.device.as_str()).collect();
        assert_eq!(
            names,
            vec!["/dev/nvme0n1p2", "/dev/sdb1", "/dev/sdc1"],
            "efi, swap and loop are hidden"
        );
        let root = &d[0];
        assert_eq!(root.name, Message::raw("fedora").to_string());
        assert_eq!(
            root.mount_point, "/",
            "root wins over the other btrfs subvolumes"
        );
        assert_eq!(root.percent, 75.0);
        assert!(!root.is_external);
        let usb = &d[1];
        assert!(usb.is_external && !usb.is_mounted);
        assert_eq!(usb.disk, "/dev/sdb");
        assert!(d[2].is_locked, "LUKS container needs unlocking");
    }

    #[test]
    fn flash_target_requires_removable_whole_disk_and_reports_capacity() {
        let (size, mounted) =
            flash_disk_info(SAMPLE, "/dev/sdb", &|_| false).expect("external disk accepted");
        assert_eq!(size, 32_000_000_000);
        assert!(mounted.is_empty());
        assert!(flash_disk_info(SAMPLE, "/dev/nvme0n1", &|_| false).is_err());
        assert!(flash_disk_info(SAMPLE, "/dev/sdb1", &|_| false).is_err());
        let mounted_sample = SAMPLE.replace(
            "\"mountpoints\":[null],\"fstype\":\"exfat\"",
            "\"mountpoints\":[\"/run/media/test\"],\"fstype\":\"exfat\"",
        );
        let (_, mounted) =
            flash_disk_info(&mounted_sample, "/dev/sdb", &|_| false).expect("USB disk accepted");
        assert_eq!(mounted, vec!["/dev/sdb1"]);
    }

    #[test]
    fn flash_targets_include_removable_whole_disks_only() {
        let targets = parse_flash_targets(SAMPLE, &|_| false);
        assert_eq!(targets.len(), 2);
        assert_eq!(targets[0].device, "/dev/sdb");
        assert_eq!(targets[0].size_bytes, 32_000_000_000);
        assert_eq!(targets[0].model, "SanDisk");
        assert!(!targets[0].is_mounted);
        assert_eq!(targets[1].device, "/dev/sdc");

        let blank_disk = r#"{"blockdevices":[{"name":"sdd","path":"/dev/sdd","model":"Blank USB","size":16000000000,"rm":true,"type":"disk","tran":"usb"}]}"#;
        let targets = parse_flash_targets(blank_disk, &|_| false);
        assert_eq!(targets.len(), 1);
        assert_eq!(targets[0].device, "/dev/sdd");
        assert_eq!(targets[0].size_bytes, 16_000_000_000);
        assert!(!targets[0].is_mounted);
    }

    #[test]
    fn flash_rejects_unsupported_image_extensions_before_device_access() {
        let error = flash_image(Path::new("/tmp/not-a-disk-image.txt"), "/dev/sdb")
            .expect_err("unsupported image should be rejected");
        assert!(error.contains("ISO, IMG, RAW, WIC, HDDIMG, or BIN"));
    }

    #[test]
    fn classifies_raw_and_compressed_flash_images() {
        assert_eq!(
            classify_flash_image(Path::new("/tmp/linux.iso"))
                .unwrap()
                .compression,
            FlashCompression::None
        );
        assert_eq!(
            classify_flash_image(Path::new("/tmp/os.img.gz"))
                .unwrap()
                .compression,
            FlashCompression::Gzip
        );
        assert_eq!(
            classify_flash_image(Path::new("/tmp/rpi.wic.xz"))
                .unwrap()
                .compression,
            FlashCompression::Xz
        );
        assert_eq!(
            classify_flash_image(Path::new("/tmp/disk.raw.zst"))
                .unwrap()
                .compression,
            FlashCompression::Zstd
        );
        assert_eq!(
            classify_flash_image(Path::new("/tmp/boot.hddimg.bz2"))
                .unwrap()
                .compression,
            FlashCompression::Bzip2
        );
        assert!(classify_flash_image(Path::new("/tmp/archive.tar.gz")).is_err());
    }

    #[test]
    fn sha256_matches_standard_test_vectors() {
        let hex =
            |bytes: [u8; 32]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
        let empty = Sha256::new().finalize();
        assert_eq!(
            hex(empty),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        let mut h = Sha256::new();
        h.update(b"abc");
        assert_eq!(
            hex(h.finalize()),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn stream_flash_writes_verifies_overflows_and_cancels() {
        let dir = std::env::temp_dir().join(format!("loaf-flash-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("sample.img");
        let dst = dir.join("usb.raw");
        let payload: Vec<u8> = (0..131072u32).map(|i| (i % 251) as u8).collect();
        std::fs::write(&src, &payload).unwrap();

        let mut dest_file = std::fs::OpenOptions::new()
            .create(true)
            .truncate(true)
            .read(true)
            .write(true)
            .open(&dst)
            .unwrap();
        let reader = FlashReader::open(&src, FlashCompression::None).unwrap();
        let summary = stream_flash_to_file(
            reader,
            &mut dest_file,
            payload.len() as u64,
            true,
            &src,
            &crate::fsops::Silent,
        )
        .expect("verified raw write");
        assert_eq!(summary.bytes_written, payload.len() as u64);
        assert!(summary.verified);
        assert_eq!(std::fs::read(&dst).unwrap(), payload);

        // Overflow is rejected cleanly before exceeding target capacity.
        let mut small_dest = std::fs::OpenOptions::new()
            .create(true)
            .truncate(true)
            .read(true)
            .write(true)
            .open(dir.join("small.raw"))
            .unwrap();
        let reader = FlashReader::open(&src, FlashCompression::None).unwrap();
        let err = stream_flash_to_file(
            reader,
            &mut small_dest,
            1024,
            false,
            &src,
            &crate::fsops::Silent,
        )
        .unwrap_err();
        assert!(err.contains("larger than"), "{err}");

        // Cancellation stops flashing immediately.
        struct AlwaysCancel;
        impl Monitor for AlwaysCancel {
            fn cancelled(&self) -> bool {
                true
            }
            fn advance(&self, _: u64, _: &Path) {}
        }
        let reader = FlashReader::open(&src, FlashCompression::None).unwrap();
        let err = stream_flash_to_file(
            reader,
            &mut small_dest,
            payload.len() as u64,
            false,
            &src,
            &AlwaysCancel,
        )
        .unwrap_err();
        assert!(err.contains("cancelled"), "{err}");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn resolves_luks_cleartext_to_backing_device_for_format() {
        assert_eq!(
            resolve_format_target("/dev/dm-0", "/dev/sdc", "/dev/sdc1", false),
            "/dev/sdc1"
        );
        assert_eq!(
            resolve_format_target("/dev/dm-0", "/dev/sdc", "/dev/sdc1", true),
            "/dev/sdc"
        );
        assert_eq!(
            resolve_format_target("/dev/sdb1", "/dev/sdb", "", false),
            "/dev/sdb1"
        );
    }

    #[test]
    fn disambiguates_duplicate_labels() {
        let json = r#"{"blockdevices":[
          {"name":"nvme0n1","path":"/dev/nvme0n1","label":null,"mountpoints":[],"fstype":null,"size":500000000000,"rm":false,"hotplug":false,"tran":"nvme","model":"FastNVMe","type":"disk","children":[
            {"name":"nvme0n1p6","path":"/dev/nvme0n1p6","label":"linux-root","mountpoints":["/var/log","/"],"fstype":"btrfs","size":80000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
            {"name":"nvme0n1p8","path":"/dev/nvme0n1p8","label":"linux-root","mountpoints":["/home"],"fstype":"btrfs","size":200000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
            {"name":"nvme0n1p9","path":"/dev/nvme0n1p9","label":"data","mountpoints":[],"fstype":"ext4","size":50000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
            {"name":"nvme0n1p10","path":"/dev/nvme0n1p10","label":"data","mountpoints":[],"fstype":"ext4","size":50000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"}
          ]}
        ]}"#;
        let d = parse_lsblk(json, &|_| Some((100, 50)), &|_| false);
        assert_eq!(d.len(), 4);
        assert_eq!(d[0].device, "/dev/nvme0n1p6");
        assert_eq!(d[0].mount_point, "/");
        assert_eq!(d[0].name, Message::raw("linux-root (/)").to_string());

        assert_eq!(d[1].device, "/dev/nvme0n1p8");
        assert_eq!(d[1].mount_point, "/home");
        assert_eq!(d[1].name, Message::raw("linux-root (/home)").to_string());

        assert_eq!(d[2].device, "/dev/nvme0n1p9");
        assert_eq!(d[2].name, Message::raw("data (nvme0n1p9)").to_string());

        assert_eq!(d[3].device, "/dev/nvme0n1p10");
        assert_eq!(d[3].name, Message::raw("data (nvme0n1p10)").to_string());
    }

    #[test]
    fn lvm_volume_spanning_disks_is_listed_once() {
        // A logical volume built from several physical volumes is reported
        // by lsblk once per PV, so the same device path appears repeatedly.
        let json = r#"{"blockdevices":[
          {"name":"sda","path":"/dev/sda","label":null,"mountpoints":[],"fstype":null,"size":500000000000,"rm":false,"hotplug":false,"tran":"sata","model":"Disk A","type":"disk","children":[
            {"name":"sda1","path":"/dev/sda1","label":null,"mountpoints":[],"fstype":"LVM2_member","size":300000000000,"rm":false,"hotplug":false,"tran":"sata","model":null,"type":"part","children":[
              {"name":"vg--root","path":"/dev/mapper/vg-root","label":null,"mountpoints":["/var/log","/"],"fstype":"ext4","size":500000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"lvm"}
            ]}
          ]},
          {"name":"sdb","path":"/dev/sdb","label":null,"mountpoints":[],"fstype":null,"size":500000000000,"rm":false,"hotplug":false,"tran":"sata","model":"Disk B","type":"disk","children":[
            {"name":"sdb1","path":"/dev/sdb1","label":null,"mountpoints":[],"fstype":"LVM2_member","size":200000000000,"rm":false,"hotplug":false,"tran":"sata","model":null,"type":"part","children":[
              {"name":"vg--root","path":"/dev/mapper/vg-root","label":null,"mountpoints":["/var/log","/"],"fstype":"ext4","size":500000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"lvm"}
            ]},
            {"name":"sdb2","path":"/dev/sdb2","label":null,"mountpoints":[],"fstype":"LVM2_member","size":100000000000,"rm":false,"hotplug":false,"tran":"sata","model":null,"type":"part","children":[
              {"name":"vg--root","path":"/dev/mapper/vg-root","label":null,"mountpoints":["/var/log","/"],"fstype":"ext4","size":500000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"lvm"}
            ]}
          ]}
        ]}"#;
        let d = parse_lsblk(json, &|_| Some((1000, 250)), &|_| false);
        assert_eq!(d.len(), 1, "the same volume must not be listed three times");
        assert_eq!(d[0].device, "/dev/mapper/vg-root");
        assert_eq!(d[0].mount_point, "/");
        assert_eq!(d[0].name, Message::key(MessageKey::DriveRoot).to_string());
        assert_eq!(
            d[0].free_bytes, 250,
            "free space must not be counted thrice"
        );
    }

    #[test]
    fn mountpoint_choice_is_independent_of_listing_order() {
        for mounts in [
            vec!["/var/log", "/home", "/"],
            vec!["/", "/home", "/var/log"],
        ] {
            assert_eq!(
                mountpoint_of(&serde_json::json!({"mountpoints": mounts})),
                "/"
            );
        }
        for mounts in [
            vec!["/var/log", "/mnt/z", "/mnt/a"],
            vec!["/mnt/a", "/mnt/z", "/var/log"],
        ] {
            assert_eq!(
                mountpoint_of(&serde_json::json!({"mountpoints": mounts})),
                "/mnt/a"
            );
        }
        assert_eq!(
            mountpoint_of(&serde_json::json!({"mountpoint": "/home"})),
            "/home"
        );
    }

    #[test]
    fn object_paths() {
        assert_eq!(
            udisks_object("/dev/sdb1"),
            "/org/freedesktop/UDisks2/block_devices/sdb1"
        );
        assert_eq!(
            udisks_object("/dev/dm-0"),
            "/org/freedesktop/UDisks2/block_devices/dm_2d0"
        );
    }

    #[test]
    fn parses_mtp_devices_metadata() {
        let json = r#"[
          {
            "name": "Redmi K20 Pro",
            "udi": "/test/phone",
            "url": "mtp://loaf/2f746573742f70686f6e65",
            "model": "Redmi K20 Pro",
            "icon": "device-mobile",
            "total_bytes": 116933570560,
            "free_bytes": 85724872704
          }
        ]"#;
        let d = parse_mtp_devices(json);
        assert_eq!(d.len(), 1);
        let phone = &d[0];
        assert_eq!(phone.name, Message::raw("Redmi K20 Pro").to_string());
        assert_eq!(phone.device, "mtp://loaf/2f746573742f70686f6e65/");
        assert!(!phone.is_mounted);
        assert!(phone.mount_point.is_empty());
        assert_eq!(phone.provider, "mtp");
        assert_eq!(phone.icon, "device-mobile");
        assert!(phone.is_external);
        assert!(!phone.is_locked);
        assert_eq!(phone.fs_type, "mtp");
        assert_eq!(phone.total_bytes, 116933570560);
        assert_eq!(phone.free_bytes, 85724872704);
        assert_eq!(phone.used_bytes, 116933570560 - 85724872704);
        assert!(phone.percent > 0.0);
    }

    #[test]
    fn parses_empty_mtp_list() {
        let d = parse_mtp_devices("[]");
        assert!(d.is_empty());
        let d_invalid = parse_mtp_devices("not-json");
        assert!(d_invalid.is_empty());
    }

    #[test]
    fn rejects_ambiguous_mtp_identity_and_block_actions() {
        assert!(parse_mtp_devices(r#"[{"name":"Phone","url":"mtp:/"}]"#).is_empty());
        let uri = "mtp://loaf/2f746573742f70686f6e65";
        assert!(mount(uri).is_err());
        assert!(unmount(uri).is_err());
        assert!(lock(uri).is_err());
        assert!(unlock(uri, "unused").is_err());
        assert!(eject(uri, &[]).is_err());
        assert!(set_label(uri, "Phone").is_err());
    }

    #[test]
    fn format_rejects_unlisted_filesystems_before_touching_the_device() {
        for filesystem in ["swap", "ext3", "ext2", ""] {
            let error = format(FormatRequest {
                device: "/dev/null",
                disk: "/dev/null",
                crypt_device: "",
                whole_disk: false,
                filesystem,
                label: "",
                table: "gpt",
                erase: false,
                size_bytes: 0,
                encrypt_passphrase: "",
                auto_remount: false,
            })
            .unwrap_err();
            assert!(error.contains("supported filesystem"), "{error}");
        }
    }

    #[test]
    fn format_enforces_the_filesystem_label_limit() {
        let error = format(FormatRequest {
            device: "/dev/null",
            disk: "/dev/null",
            crypt_device: "",
            whole_disk: false,
            filesystem: "vfat",
            label: "a-label-that-is-too-long",
            table: "gpt",
            erase: false,
            size_bytes: 0,
            encrypt_passphrase: "",
            auto_remount: false,
        })
        .unwrap_err();
        assert!(error.contains("at most 11 characters"), "{error}");
    }

    #[test]
    fn lists_this_machine() {
        // Smoke test: must not panic; most machines have at least one drive.
        let _ = list();
    }
}
