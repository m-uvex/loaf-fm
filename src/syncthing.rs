//! Syncthing integration: when a folder Loaf shows is synced by the local
//! Syncthing, report its sync state and offer rescan, pause and the web UI.
//! Everything goes through Syncthing's own REST API with the key from its
//! config; nothing runs when Syncthing isn't set up.

use crate::util;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq)]
struct Folder {
    id: String,
    label: String,
    path: PathBuf,
}

#[derive(Clone, Debug, PartialEq)]
struct Gui {
    address: String,
    api_key: String,
    tls: bool,
}

/// Where Syncthing keeps `config.xml`: the newer state dir first, then the
/// older config dir.
fn config_path() -> Option<PathBuf> {
    let home = util::home();
    let state = std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".local/state"));
    let config = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".config"));
    [
        state.join("syncthing/config.xml"),
        config.join("syncthing/config.xml"),
    ]
    .into_iter()
    .find(|p| p.is_file())
}

fn unescape_xml(s: &str) -> String {
    s.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// The value of `name="..."` inside one XML start tag.
fn attr(tag: &str, name: &str) -> Option<String> {
    let needle = format!(" {name}=\"");
    let start = tag.find(&needle)? + needle.len();
    let end = tag[start..].find('"')? + start;
    Some(unescape_xml(&tag[start..end]))
}

/// The text of the first `<name>...</name>` inside `xml`.
fn element(xml: &str, name: &str) -> Option<String> {
    let open = format!("<{name}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&format!("</{name}>"))? + start;
    Some(unescape_xml(xml[start..end].trim()))
}

fn expand_home(path: &str) -> PathBuf {
    match path.strip_prefix("~/") {
        Some(rest) => util::home().join(rest),
        None if path == "~" => util::home(),
        None => PathBuf::from(path),
    }
}

fn parse_config(xml: &str) -> (Option<Gui>, Vec<Folder>) {
    let gui = xml.find("<gui ").and_then(|start| {
        let rest = &xml[start..];
        let tag_end = rest.find('>')?;
        let body_end = rest.find("</gui>")?;
        let body = &rest[..body_end];
        let api_key = element(body, "apikey").filter(|k| !k.is_empty())?;
        Some(Gui {
            address: element(body, "address").unwrap_or_else(|| "127.0.0.1:8384".into()),
            api_key,
            tls: attr(&rest[..tag_end], "tls").as_deref() == Some("true"),
        })
    });
    let mut folders = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find("<folder ") {
        let after = &rest[start..];
        let Some(tag_end) = after.find('>') else {
            break;
        };
        let tag = &after[..tag_end];
        if let (Some(id), Some(path)) = (attr(tag, "id"), attr(tag, "path")) {
            let label = attr(tag, "label")
                .filter(|l| !l.is_empty())
                .unwrap_or_else(|| id.clone());
            folders.push(Folder {
                id,
                label,
                path: expand_home(&path),
            });
        }
        rest = &after[tag_end..];
    }
    (gui, folders)
}

fn load() -> Option<(Gui, Vec<Folder>)> {
    let xml = std::fs::read_to_string(config_path()?).ok()?;
    match parse_config(&xml) {
        (Some(gui), folders) => Some((gui, folders)),
        _ => None,
    }
}

/// `host:port` to connect to. A GUI listening on every address is reached
/// on loopback.
fn connect_address(address: &str) -> String {
    let address = address
        .trim_start_matches("http://")
        .trim_start_matches("https://");
    match address.rsplit_once(':') {
        Some(("0.0.0.0" | "" | "[::]", port)) => format!("127.0.0.1:{port}"),
        _ => address.to_string(),
    }
}

/// One REST call. Plain HTTP goes over a socket; a TLS GUI goes through curl.
fn rest(
    gui: &Gui,
    method: &str,
    path: &str,
    body: Option<&serde_json::Value>,
) -> Result<serde_json::Value, String> {
    let address = connect_address(&gui.address);
    let payload = body.map(|b| b.to_string()).unwrap_or_default();
    if gui.tls {
        let curl = util::which("curl").ok_or("curl not found")?;
        let mut cmd = std::process::Command::new(curl);
        // The key goes in through stdin so it never shows in the process list.
        cmd.args(["-sk", "--max-time", "5", "-K", "-", "-X", method])
            .args([
                "-H",
                "Content-Type: application/json",
                "-w",
                "\n%{http_code}",
            ]);
        if body.is_some() {
            cmd.args(["--data-binary", &payload]);
        }
        cmd.arg(format!("https://{address}{path}"));
        let config = format!("header = \"X-API-Key: {}\"\n", gui.api_key);
        let (_, out, err) = util::run_capture(cmd, Some(config.as_bytes()));
        let (body, code) = out.rsplit_once('\n').unwrap_or(("", out.as_str()));
        if !code.trim().starts_with('2') {
            return Err(if code.trim() == "000" {
                err.trim().to_string()
            } else {
                format!("Syncthing answered {}", code.trim())
            });
        }
        return Ok(serde_json::from_str(body).unwrap_or(serde_json::Value::Null));
    }
    use std::io::{Read, Write};
    use std::net::{TcpStream, ToSocketAddrs};
    use std::time::Duration;
    let addr = address
        .to_socket_addrs()
        .map_err(|e| e.to_string())?
        .next()
        .ok_or("no address")?;
    let mut stream =
        TcpStream::connect_timeout(&addr, Duration::from_secs(2)).map_err(|e| e.to_string())?;
    stream.set_read_timeout(Some(Duration::from_secs(5))).ok();
    let request = format!(
        "{method} {path} HTTP/1.0\r\nHost: {address}\r\nX-API-Key: {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
        gui.api_key,
        payload.len()
    );
    stream
        .write_all(request.as_bytes())
        .map_err(|e| e.to_string())?;
    let mut resp = String::new();
    stream
        .read_to_string(&mut resp)
        .map_err(|e| e.to_string())?;
    let (head, body) = resp.split_once("\r\n\r\n").ok_or("malformed response")?;
    let status = head.split_whitespace().nth(1).unwrap_or("");
    if !status.starts_with('2') {
        return Err(head.lines().next().unwrap_or("request failed").to_string());
    }
    Ok(serde_json::from_str(body).unwrap_or(serde_json::Value::Null))
}

/// The synced folder holding `path`: the deepest one, should folders nest.
fn folder_for<'a>(folders: &'a [Folder], path: &Path) -> Option<&'a Folder> {
    folders
        .iter()
        .filter(|f| path.starts_with(&f.path))
        .max_by_key(|f| f.path.components().count())
}

/// Sync state of the folder holding `path`, as JSON for the pane:
/// `{id, label, root, state, percent, paused, errors, url}`, or `{}` when
/// the path isn't synced or Syncthing can't be reached.
pub fn status_json(path: &str) -> serde_json::Value {
    let empty = serde_json::json!({});
    let Some((gui, folders)) = load() else {
        return empty;
    };
    let Some(folder) = folder_for(&folders, Path::new(path)) else {
        return empty;
    };
    let id = folder.id.clone();
    let Ok(status) = rest(
        &gui,
        "GET",
        &format!("/rest/db/status?folder={}", encode(&id)),
        None,
    ) else {
        return empty;
    };
    let config = rest(
        &gui,
        "GET",
        &format!("/rest/config/folders/{}", encode(&id)),
        None,
    )
    .unwrap_or_default();
    let num = |v: &serde_json::Value, k: &str| v.get(k).and_then(|n| n.as_f64()).unwrap_or(0.0);
    let global = num(&status, "globalBytes");
    let need = num(&status, "needBytes");
    let percent = if global > 0.0 {
        ((global - need) / global * 100.0).clamp(0.0, 100.0).floor()
    } else {
        100.0
    };
    let errors = num(&status, "errors") + num(&status, "pullErrors");
    let scheme = if gui.tls { "https" } else { "http" };
    serde_json::json!({
        "id": id,
        "label": folder.label,
        "root": folder.path.to_string_lossy(),
        "state": status.get("state").and_then(|s| s.as_str()).unwrap_or(""),
        "percent": percent,
        "paused": config.get("paused").and_then(|p| p.as_bool()).unwrap_or(false),
        "errors": errors,
        "url": format!("{scheme}://{}/", connect_address(&gui.address)),
    })
}

/// Percent-encodes a folder id for a query string or path.
fn encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// Asks Syncthing to rescan a folder now.
pub fn rescan(folder_id: &str) -> Result<(), String> {
    let (gui, _) = load().ok_or("Syncthing isn't set up")?;
    rest(
        &gui,
        "POST",
        &format!("/rest/db/scan?folder={}", encode(folder_id)),
        None,
    )
    .map(|_| ())
}

/// Pauses or resumes syncing a folder.
pub fn set_paused(folder_id: &str, paused: bool) -> Result<(), String> {
    let (gui, _) = load().ok_or("Syncthing isn't set up")?;
    let body = serde_json::json!({ "paused": paused });
    rest(
        &gui,
        "PATCH",
        &format!("/rest/config/folders/{}", encode(folder_id)),
        Some(&body),
    )
    .map(|_| ())
}

/// The API connection, or a plain reason it isn't available.
fn gui() -> Result<Gui, String> {
    let xml =
        std::fs::read_to_string(config_path().ok_or("Syncthing isn't set up on this computer")?)
            .map_err(|e| e.to_string())?;
    parse_config(&xml)
        .0
        .ok_or_else(|| "Syncthing's web interface is turned off".to_string())
}

fn str_of(v: &serde_json::Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string()
}

/// Everything the Sync settings page shows, in one JSON object:
/// `{installed, running, error, myId, myName, url, folders, devices,
/// pendingDevices, pendingFolders}`.
pub fn installed() -> bool {
    util::which("syncthing").is_some() || config_path().is_some()
}

pub fn overview_json() -> serde_json::Value {
    let installed = installed();
    let gui = match gui() {
        Ok(g) => g,
        Err(e) => {
            return serde_json::json!({ "installed": installed, "running": false, "error": e })
        }
    };
    let scheme = if gui.tls { "https" } else { "http" };
    let url = format!("{scheme}://{}/", connect_address(&gui.address));
    let status = match rest(&gui, "GET", "/rest/system/status", None) {
        Ok(v) => v,
        Err(_) => {
            return serde_json::json!({
                "installed": installed, "running": false, "url": url,
                "error": "Syncthing isn't running",
            })
        }
    };
    let my_id = str_of(&status, "myID");
    let config = rest(&gui, "GET", "/rest/config", None).unwrap_or_default();
    let connections = rest(&gui, "GET", "/rest/system/connections", None).unwrap_or_default();
    let empty = Vec::new();
    let devices_cfg = config
        .get("devices")
        .and_then(|d| d.as_array())
        .unwrap_or(&empty);
    let name_of = |id: &str| -> String {
        devices_cfg
            .iter()
            .find(|d| str_of(d, "deviceID") == id)
            .map(|d| str_of(d, "name"))
            .filter(|n| !n.is_empty())
            .unwrap_or_else(|| id.chars().take(7).collect())
    };
    let my_name = name_of(&my_id);
    let devices: Vec<serde_json::Value> = devices_cfg
        .iter()
        .filter(|d| str_of(d, "deviceID") != my_id)
        .map(|d| {
            let id = str_of(d, "deviceID");
            let connected = connections
                .pointer(&format!("/connections/{id}/connected"))
                .and_then(|c| c.as_bool())
                .unwrap_or(false);
            serde_json::json!({
                "id": id,
                "name": name_of(&id),
                "connected": connected,
                "paused": d.get("paused").and_then(|p| p.as_bool()).unwrap_or(false),
            })
        })
        .collect();
    let folders: Vec<serde_json::Value> = config
        .get("folders")
        .and_then(|f| f.as_array())
        .unwrap_or(&empty)
        .iter()
        .map(|f| {
            let id = str_of(f, "id");
            let st = rest(&gui, "GET", &format!("/rest/db/status?folder={}", encode(&id)), None)
                .unwrap_or_default();
            let num = |k: &str| st.get(k).and_then(|n| n.as_f64()).unwrap_or(0.0);
            let (global, need) = (num("globalBytes"), num("needBytes"));
            let label = str_of(f, "label");
            let shared: Vec<String> = f
                .get("devices")
                .and_then(|d| d.as_array())
                .unwrap_or(&empty)
                .iter()
                .map(|d| str_of(d, "deviceID"))
                .filter(|d| *d != my_id)
                .collect();
            // How far along each other device is with this folder.
            let remotes: Vec<serde_json::Value> = shared
                .iter()
                .map(|dev| {
                    let c = rest(
                        &gui,
                        "GET",
                        &format!("/rest/db/completion?folder={}&device={}", encode(&id), encode(dev)),
                        None,
                    )
                    .unwrap_or_default();
                    let connected = connections
                        .pointer(&format!("/connections/{dev}/connected"))
                        .and_then(|c| c.as_bool())
                        .unwrap_or(false);
                    serde_json::json!({
                        "id": dev,
                        "name": name_of(dev),
                        "connected": connected,
                        "completion": c.get("completion").and_then(|n| n.as_f64()).unwrap_or(0.0).floor(),
                    })
                })
                .collect();
            serde_json::json!({
                "remotes": remotes,
                "id": id,
                "label": if label.is_empty() { id.clone() } else { label },
                "path": expand_home(&str_of(f, "path")).to_string_lossy(),
                "paused": f.get("paused").and_then(|p| p.as_bool()).unwrap_or(false),
                "state": str_of(&st, "state"),
                "percent": if global > 0.0 { ((global - need) / global * 100.0).clamp(0.0, 100.0).floor() } else { 100.0 },
                "errors": num("errors") + num("pullErrors"),
                "devices": shared,
            })
        })
        .collect();
    let pending_devices: Vec<serde_json::Value> =
        rest(&gui, "GET", "/rest/cluster/pending/devices", None)
            .ok()
            .and_then(|v| v.as_object().cloned())
            .unwrap_or_default()
            .into_iter()
            .map(|(id, info)| serde_json::json!({ "id": id, "name": str_of(&info, "name") }))
            .collect();
    let mut pending_folders = Vec::new();
    if let Some(map) = rest(&gui, "GET", "/rest/cluster/pending/folders", None)
        .ok()
        .and_then(|v| v.as_object().cloned())
    {
        for (folder_id, info) in map {
            if let Some(offers) = info.get("offeredBy").and_then(|o| o.as_object()) {
                for (device, offer) in offers {
                    let label = str_of(offer, "label");
                    let label = if label.is_empty() {
                        folder_id.clone()
                    } else {
                        label
                    };
                    pending_folders.push(serde_json::json!({
                        "id": folder_id,
                        "label": label,
                        "device": device,
                        "deviceName": name_of(device),
                    }));
                }
            }
        }
    }
    serde_json::json!({
        "installed": true,
        "running": true,
        "myId": my_id,
        "myName": my_name,
        "url": url,
        "folders": folders,
        "devices": devices,
        "pendingDevices": pending_devices,
        "pendingFolders": pending_folders,
    })
}

/// Device IDs are 56 base32 characters, usually in eight dash-separated
/// groups. Returns the cleaned-up ID, or None if it can't be one.
fn normalize_device_id(raw: &str) -> Option<String> {
    let compact: String = raw
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .map(|c| c.to_ascii_uppercase())
        .collect();
    if compact.len() != 56
        || !compact
            .chars()
            .all(|c| c.is_ascii_uppercase() || ('2'..='7').contains(&c))
    {
        return None;
    }
    Some(
        compact
            .as_bytes()
            .chunks(7)
            .map(|c| std::str::from_utf8(c).unwrap_or(""))
            .collect::<Vec<_>>()
            .join("-"),
    )
}

/// A new folder ID in Syncthing's own style: `abcde-fghij`.
fn new_folder_id() -> String {
    let mut bytes = [0u8; 10];
    if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
        use std::io::Read;
        let _ = f.read_exact(&mut bytes);
    }
    const ALPHABET: &[u8] = b"abcdefghijkmnopqrstuvwxyz23456789";
    let s: String = bytes
        .iter()
        .map(|b| ALPHABET[*b as usize % ALPHABET.len()] as char)
        .collect();
    format!("{}-{}", &s[..5], &s[5..])
}

/// Starts syncing `path`, shared with `devices`. `id` is kept when accepting
/// a folder another device offered, so both sides join up.
pub fn add_folder(
    path: &str,
    label: &str,
    devices: &[String],
    id: Option<&str>,
) -> Result<(), String> {
    let gui = gui()?;
    let path = path.trim();
    if path.is_empty() {
        return Err("Choose a folder to sync".into());
    }
    let full = expand_home(path);
    if !full.is_absolute() {
        return Err("Use a full folder path, like ~/Sync/Photos".into());
    }
    std::fs::create_dir_all(&full).map_err(|e| format!("Can't create that folder: {e}"))?;
    let label = if label.trim().is_empty() {
        full.file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Folder".into())
    } else {
        label.trim().to_string()
    };
    let devices: Vec<serde_json::Value> = devices
        .iter()
        .map(|d| serde_json::json!({ "deviceID": d }))
        .collect();
    let folder = serde_json::json!({
        "id": id.map(str::to_string).unwrap_or_else(new_folder_id),
        "label": label,
        "path": full.to_string_lossy(),
        "type": "sendreceive",
        "devices": devices,
    });
    rest(&gui, "POST", "/rest/config/folders", Some(&folder)).map(|_| ())
}

/// Stops syncing a folder. Its files stay where they are.
pub fn remove_folder(folder_id: &str) -> Result<(), String> {
    let gui = gui()?;
    rest(
        &gui,
        "DELETE",
        &format!("/rest/config/folders/{}", encode(folder_id)),
        None,
    )
    .map(|_| ())
}

/// Which other devices a folder is shared with.
pub fn set_folder_devices(folder_id: &str, devices: &[String]) -> Result<(), String> {
    let gui = gui()?;
    let my_id = rest(&gui, "GET", "/rest/system/status", None).map(|s| str_of(&s, "myID"))?;
    let mut list: Vec<serde_json::Value> = vec![serde_json::json!({ "deviceID": my_id })];
    list.extend(devices.iter().map(|d| serde_json::json!({ "deviceID": d })));
    let body = serde_json::json!({ "devices": list });
    rest(
        &gui,
        "PATCH",
        &format!("/rest/config/folders/{}", encode(folder_id)),
        Some(&body),
    )
    .map(|_| ())
}

/// Adds another device by its ID, so folders can be shared with it.
pub fn add_device(raw_id: &str, name: &str) -> Result<(), String> {
    let id = normalize_device_id(raw_id).ok_or("That doesn't look like a Syncthing device ID")?;
    let gui = gui()?;
    let body = serde_json::json!({ "deviceID": id, "name": name.trim() });
    rest(&gui, "POST", "/rest/config/devices", Some(&body)).map(|_| ())
}

pub fn remove_device(id: &str) -> Result<(), String> {
    let gui = gui()?;
    rest(
        &gui,
        "DELETE",
        &format!("/rest/config/devices/{}", encode(id)),
        None,
    )
    .map(|_| ())
}

/// Turns down a device or folder offer so it stops being asked about.
pub fn dismiss_pending(device: &str, folder: Option<&str>) -> Result<(), String> {
    let gui = gui()?;
    let path = match folder {
        Some(f) => format!(
            "/rest/cluster/pending/folders?folder={}&device={}",
            encode(f),
            encode(device)
        ),
        None => format!("/rest/cluster/pending/devices?device={}", encode(device)),
    };
    rest(&gui, "DELETE", &path, None).map(|_| ())
}

/// Starts Syncthing: its user service when there is one, else in the background.
pub fn start() -> Result<(), String> {
    if let Some(systemctl) = util::which("systemctl") {
        let mut cmd = std::process::Command::new(systemctl);
        cmd.args(["--user", "start", "syncthing.service"]);
        if util::run_capture(cmd, None).0 {
            return Ok(());
        }
    }
    let bin = util::which("syncthing").ok_or("Syncthing isn't installed")?;
    use std::os::unix::process::CommandExt;
    std::process::Command::new(bin)
        .args(["serve", "--no-browser"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .process_group(0)
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    const CONFIG: &str = r#"<configuration version="37">
    <folder id="abcd-1234" label="Notes &amp; Docs" path="/home/u/Notes" type="sendreceive" paused="false">
        <device id="X"></device>
    </folder>
    <folder id="photos" label="" path="~/Pictures/Phone" type="receiveonly">
    </folder>
    <gui enabled="true" tls="false" debugging="false">
        <address>0.0.0.0:8384</address>
        <apikey>secret-key</apikey>
    </gui>
</configuration>"#;

    #[test]
    fn parses_gui_and_folders() {
        let (gui, folders) = parse_config(CONFIG);
        let gui = gui.expect("gui");
        assert_eq!(gui.api_key, "secret-key");
        assert!(!gui.tls);
        assert_eq!(connect_address(&gui.address), "127.0.0.1:8384");
        assert_eq!(folders.len(), 2);
        assert_eq!(folders[0].label, "Notes & Docs");
        assert_eq!(folders[1].label, "photos");
        assert_eq!(folders[1].path, util::home().join("Pictures/Phone"));
    }

    #[test]
    fn no_api_key_means_no_gui() {
        let (gui, _) = parse_config("<gui tls=\"false\"><address>x</address></gui>");
        assert!(gui.is_none());
    }

    #[test]
    fn picks_the_deepest_synced_folder() {
        let folders = vec![
            Folder {
                id: "a".into(),
                label: "a".into(),
                path: "/s".into(),
            },
            Folder {
                id: "b".into(),
                label: "b".into(),
                path: "/s/inner".into(),
            },
        ];
        assert_eq!(
            folder_for(&folders, Path::new("/s/inner/x")).map(|f| f.id.as_str()),
            Some("b")
        );
        assert_eq!(
            folder_for(&folders, Path::new("/s/other")).map(|f| f.id.as_str()),
            Some("a")
        );
        assert!(folder_for(&folders, Path::new("/elsewhere")).is_none());
        assert!(folder_for(&folders, Path::new("/sibling")).is_none());
    }

    #[test]
    fn device_ids_are_cleaned_up() {
        let id = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD";
        assert_eq!(
            normalize_device_id(&id.to_lowercase().replace('-', " ")).as_deref(),
            Some(id)
        );
        assert!(normalize_device_id("not an id").is_none());
        assert!(normalize_device_id(&id[..40]).is_none());
        let f = new_folder_id();
        assert_eq!(f.len(), 11);
        assert_eq!(&f[5..6], "-");
    }

    #[test]
    fn encodes_ids() {
        assert_eq!(encode("abcd-1234"), "abcd-1234");
        assert_eq!(encode("a b/c"), "a%20b%2Fc");
    }
}
