//! NectarLink integration. Everything goes through the NectarLink desktop
//! app: phones come from its Local API, sending uses the API too, and a
//! phone's files are the folder the app mounts at `~/Nectarlink/<Phone name>`.

use crate::device_page::Battery;
use crate::drives::Drive;
use crate::message::{Message, MessageKey};

#[derive(Clone, Debug)]
pub struct ConnectedDevice {
    pub id: String,
    pub name: String,
    pub device_type: String,
    pub is_online: bool,
    /// How the app reaches it: "lan", "usb", "relay", "connecting" or "offline".
    pub link: String,
    pub battery: Option<Battery>,
}

pub fn device_uri(id: &str) -> String {
    format!("nectarlink://{}", id)
}

pub fn parse_device_id(uri: &str) -> Option<&str> {
    uri.strip_prefix("nectarlink://")
        .filter(|id| !id.is_empty())
}

#[derive(serde::Deserialize)]
struct ApiTokenFile {
    port: u16,
    token: String,
}

/// NectarLink desktop's data dir (`$XDG_DATA_HOME/Nectarlink`, `~/.local/share/Nectarlink`).
fn desktop_data_dir() -> Option<std::path::PathBuf> {
    let base = std::env::var_os("XDG_DATA_HOME")
        .map(std::path::PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|h| std::path::PathBuf::from(h).join(".local/share"))
        })?;
    Some(base.join("Nectarlink"))
}

/// GET a JSON path from the desktop app's Local automation API on loopback.
/// Fails when the API is disabled (no `api-token.json`) or the desktop isn't running.
enum ApiError {
    /// Nothing was sent (API off, desktop not running, or the connection failed). Safe to fall back.
    NotReachable(String),
    /// The request was sent, so the desktop may already have acted. Never fall back.
    Failed(String),
}

fn api_call(
    method: &str,
    path: &str,
    body: Option<&serde_json::Value>,
) -> Result<serde_json::Value, ApiError> {
    use std::io::{Read, Write};
    use std::net::{SocketAddr, TcpStream};
    use std::time::Duration;

    let dir = desktop_data_dir().ok_or_else(|| ApiError::NotReachable("no data dir".into()))?;
    let raw = std::fs::read_to_string(dir.join("api-token.json"))
        .map_err(|e| ApiError::NotReachable(e.to_string()))?;
    let cfg: ApiTokenFile =
        serde_json::from_str(&raw).map_err(|e| ApiError::NotReachable(e.to_string()))?;
    let addr = SocketAddr::from(([127, 0, 0, 1], cfg.port));
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_secs(2))
        .map_err(|e| ApiError::NotReachable(e.to_string()))?;
    let payload = body.map(|b| b.to_string()).unwrap_or_default();
    let request = format!(
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nAuthorization: Bearer {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
        cfg.port,
        cfg.token,
        payload.len()
    );
    stream
        .write_all(request.as_bytes())
        .map_err(|e| ApiError::NotReachable(e.to_string()))?;
    // No read timeout after sending: a send can take minutes, and a retry would send twice.
    let mut resp = String::new();
    stream
        .read_to_string(&mut resp)
        .map_err(|e| ApiError::Failed(e.to_string()))?;
    let (head, body) = resp
        .split_once("\r\n\r\n")
        .ok_or_else(|| ApiError::Failed("malformed response from NectarLink Local API".into()))?;
    if !head.starts_with("HTTP/1.1 200") {
        return Err(ApiError::Failed(
            head.lines().next().unwrap_or("request failed").to_string(),
        ));
    }
    serde_json::from_str(body).map_err(|e| ApiError::Failed(e.to_string()))
}

fn api_get_json(path: &str) -> Result<serde_json::Value, String> {
    match api_call("GET", path, None) {
        Ok(v) => Ok(v),
        Err(ApiError::NotReachable(e) | ApiError::Failed(e)) => Err(e),
    }
}

fn api_device(v: &serde_json::Value) -> Option<ConnectedDevice> {
    let id = v.get("id")?.as_str()?.to_string();
    let name = v.get("name")?.as_str()?.to_string();
    let platform = v
        .get("platform")
        .and_then(|p| p.as_str())
        .unwrap_or("")
        .to_lowercase();
    let device_type = match platform.as_str() {
        "linux" | "windows" | "macos" | "mac" => "desktop",
        _ => "phone",
    }
    .to_string();
    let is_online = v.get("online").and_then(|o| o.as_bool()).unwrap_or(false);
    let link = v
        .get("link")
        .and_then(|l| l.as_str())
        .unwrap_or("")
        .to_string();
    let battery = v.get("battery").and_then(|b| {
        Some(Battery {
            level: b.get("level")?.as_u64()?.min(100) as u8,
            charging: b.get("charging").and_then(|c| c.as_bool()).unwrap_or(false),
        })
    });
    Some(ConnectedDevice {
        id,
        name,
        device_type,
        is_online,
        link,
        battery,
    })
}

fn paired() -> Result<Vec<ConnectedDevice>, String> {
    let reply = api_get_json("/v1/devices")?;
    Ok(reply
        .get("devices")
        .and_then(|d| d.as_array())
        .map(|arr| arr.iter().filter_map(api_device).collect())
        .unwrap_or_default())
}

pub fn list_paired() -> Vec<ConnectedDevice> {
    paired().unwrap_or_default()
}

/// One paired device. `Err` when the app can't be asked, `Ok(None)` when it
/// doesn't know the device.
pub fn find(id: &str) -> Result<Option<ConnectedDevice>, String> {
    Ok(paired()?.into_iter().find(|d| d.id == id))
}

pub fn icon_for(device_type: &str) -> &'static str {
    match device_type {
        "tablet" => "device-tablet",
        "desktop" | "laptop" | "pc" => "laptop",
        "tv" => "television",
        _ => "device-mobile",
    }
}

pub fn to_drives() -> Vec<Drive> {
    list_paired()
        .into_iter()
        .map(|d| {
            // Offline phones open through `open_path`, which says why.
            let mount_point = if d.is_online {
                mount_path(&d.id, &d.name).unwrap_or_default()
            } else {
                String::new()
            };
            Drive {
                name: Message::raw(d.name).to_string(),
                device: device_uri(&d.id),
                disk: String::new(),
                is_mounted: !mount_point.is_empty(),
                mount_point,
                is_external: true,
                is_locked: false,
                is_encrypted: false,
                crypt_device: String::new(),
                disk_size_bytes: 0,
                fs_type: "nectarlink".to_string(),
                total_bytes: 0,
                used_bytes: 0,
                free_bytes: 0,
                total_str: String::new(),
                used_str: String::new(),
                free_str: String::new(),
                percent: 0.0,
                model: d.device_type.clone(),
                provider: "nectarlink".to_string(),
                icon: icon_for(&d.device_type).to_string(),
                online: d.is_online,
                routes: Vec::new(),
            }
        })
        .collect()
}

pub fn send_files(device_id: &str, paths: &[String]) -> Result<(), String> {
    if paths.is_empty() {
        return Err("No files to share".to_string());
    }
    let body = serde_json::json!({ "device": device_id, "paths": paths });
    match api_call("POST", "/v1/send", Some(&body)) {
        Ok(v) if v.get("ok").and_then(|o| o.as_bool()) == Some(true) => Ok(()),
        Ok(v) => Err(v
            .get("error")
            .and_then(|e| e.as_str())
            .unwrap_or("send failed")
            .to_string()),
        Err(ApiError::Failed(e)) => Err(e),
        Err(ApiError::NotReachable(_)) => {
            Err(Message::key(MessageKey::NectarlinkAppClosed).to_string())
        }
    }
}

/// Unescapes a `/proc/mounts` field (`\040` for a space and so on).
fn unescape_mount_field(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\\'
            && i + 3 < b.len()
            && b[i + 1..i + 4].iter().all(|c| (b'0'..=b'7').contains(c))
        {
            out.push((b[i + 1] - b'0') * 64 + (b[i + 2] - b'0') * 8 + (b[i + 3] - b'0'));
            i += 4;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Folders the NectarLink app has mounted for its phones (`~/Nectarlink/<Phone name>`).
fn app_mounts(mounts: &str) -> Vec<String> {
    mounts
        .lines()
        .filter_map(|line| {
            let mut fields = line.split(' ');
            let (_src, target, fs) = (fields.next()?, fields.next()?, fields.next()?);
            (fs == "fuse.nectarlink").then(|| unescape_mount_field(target))
        })
        .collect()
}

/// The folder name the app gives a phone: its name with characters that are
/// unsafe in file names blanked, spaces squeezed and trailing dots dropped.
fn folder_name(device_name: &str) -> String {
    let cleaned: String = device_name
        .chars()
        .map(|c| {
            if c.is_control() || r#"<>:"/\|?*"#.contains(c) {
                ' '
            } else {
                c
            }
        })
        .collect();
    let name: String = cleaned
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .trim_end_matches(['.', ' '])
        .chars()
        .take(64)
        .collect();
    if name.is_empty() {
        "Phone".into()
    } else {
        name
    }
}

/// Picks this phone's folder among the app's mounts. Two phones with the same
/// name get the first 8 characters of their id appended, so that wins.
fn pick_mount(mounts: &[String], device_id: &str, device_name: &str) -> Option<String> {
    let folder = folder_name(device_name);
    let short = device_id.get(..8).unwrap_or(device_id);
    let base = |m: &String| {
        std::path::Path::new(m)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
    };
    let with_id = format!("{folder} ({short})");
    mounts
        .iter()
        .find(|m| base(m).is_some_and(|b| b.eq_ignore_ascii_case(&with_id)))
        .or_else(|| {
            mounts
                .iter()
                .find(|m| base(m).is_some_and(|b| b.eq_ignore_ascii_case(&folder)))
        })
        .cloned()
}

/// Where the NectarLink app has this phone's storage mounted, if it does.
pub fn mount_path(device_id: &str, device_name: &str) -> Option<String> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    pick_mount(&app_mounts(&mounts), device_id, device_name)
}

/// The phone a path inside the app's mounts belongs to: its mount root and
/// name (the folder is named after the phone).
pub fn mount_for_path(path: &std::path::Path) -> Option<(std::path::PathBuf, String)> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    let root = app_mounts(&mounts)
        .into_iter()
        .map(std::path::PathBuf::from)
        .find(|m| path.starts_with(m))?;
    let name = root.file_name()?.to_string_lossy().into_owned();
    Some((root, name))
}

/// Why a folder inside a phone's mount came back empty, when the phone is
/// offline: the app's mount lists nothing then instead of failing.
pub fn offline_reason(dir: &std::path::Path) -> Option<String> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    let mounts = app_mounts(&mounts);
    let mount = mounts.iter().find(|m| dir.starts_with(m))?;
    let device = list_paired()
        .into_iter()
        .find(|d| pick_mount(&mounts, &d.id, &d.name).as_ref() == Some(mount))?;
    (!device.is_online).then(|| {
        Message::key(MessageKey::PhoneOffline)
            .text(device.name)
            .to_string()
    })
}

/// Opening a phone: its mounted folder, or why there is none.
pub fn open_path(device_id: &str) -> Result<String, String> {
    let Some(device) = list_paired().into_iter().find(|d| d.id == device_id) else {
        return Err(Message::key(MessageKey::NectarlinkAppClosed).to_string());
    };
    if !device.is_online {
        return Err(Message::key(MessageKey::PhoneOffline)
            .text(device.name)
            .to_string());
    }
    mount_path(&device.id, &device.name).ok_or_else(|| {
        Message::key(MessageKey::NectarlinkStorageOff)
            .text(device.name)
            .to_string()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn api_device_maps_desktop_device_json() {
        let v = serde_json::json!({
            "id": "i3nqq3uo6ccpag31gz93bfi3ne6duqzek6ymso6bhf9kzdrno6hy",
            "name": "Nothing Phone (3a) Pro",
            "platform": "android",
            "online": true,
            "link": "usb",
            "battery": null
        });
        let d = api_device(&v).expect("device parses");
        assert_eq!(d.id, "i3nqq3uo6ccpag31gz93bfi3ne6duqzek6ymso6bhf9kzdrno6hy");
        assert_eq!(d.name, "Nothing Phone (3a) Pro");
        assert_eq!(d.device_type, "phone");
        assert!(d.is_online);
        assert_eq!(d.link, "usb");
        assert_eq!(d.battery, None);
    }

    #[test]
    fn api_device_reads_battery() {
        let v = serde_json::json!({
            "id": "a", "name": "Pixel", "platform": "android", "online": true,
            "link": "lan", "battery": { "level": 84, "charging": true }
        });
        assert_eq!(
            api_device(&v).and_then(|d| d.battery),
            Some(Battery {
                level: 84,
                charging: true
            })
        );
    }

    #[test]
    fn api_device_rejects_missing_id() {
        assert!(api_device(&serde_json::json!({ "name": "x" })).is_none());
    }

    #[test]
    fn app_mounts_reads_escaped_fuse_targets() {
        let mounts = "/dev/nvme0n1p2 / ext4 rw 0 0\n\
nectarlink /home/a/Nectarlink/Nothing\\040Phone\\040(3a)\\040Pro fuse.nectarlink rw,nosuid 0 0\n\
kdeconnect@x /run/user/1000/x fuse.sshfs rw 0 0\n";
        assert_eq!(
            app_mounts(mounts),
            vec!["/home/a/Nectarlink/Nothing Phone (3a) Pro".to_string()]
        );
    }

    #[test]
    fn pick_mount_prefers_the_id_suffixed_folder() {
        let id = "i3nqq3uo6ccpag31gz93bfi3ne6duqzek6ymso6bhf9kzdrno6hy";
        let plain = "/h/Nectarlink/Pixel 9".to_string();
        let suffixed = "/h/Nectarlink/Pixel 9 (i3nqq3uo)".to_string();
        assert_eq!(
            pick_mount(std::slice::from_ref(&plain), id, "Pixel 9"),
            Some(plain.clone())
        );
        assert_eq!(
            pick_mount(&[plain.clone(), suffixed.clone()], id, "Pixel 9"),
            Some(suffixed)
        );
        assert_eq!(pick_mount(&[plain], id, "Galaxy"), None);
    }

    #[test]
    fn folder_name_matches_the_app() {
        assert_eq!(folder_name("Pixel 9 Pro"), "Pixel 9 Pro");
        assert_eq!(folder_name("a/b:c.."), "a b c");
        assert_eq!(folder_name("  "), "Phone");
    }

    #[test]
    fn send_files_rejects_empty_paths_before_any_io() {
        assert_eq!(send_files("abc", &[]), Err("No files to share".to_string()));
    }
}
