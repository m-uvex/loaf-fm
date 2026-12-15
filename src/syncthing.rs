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
        cmd.args(["-sk", "--max-time", "5", "-X", method, "-H"])
            .arg(format!("X-API-Key: {}", gui.api_key))
            .args([
                "-H",
                "Content-Type: application/json",
                "--data-binary",
                &payload,
            ])
            .arg(format!("https://{address}{path}"));
        let (ok, out, err) = util::run_capture(cmd, None);
        if !ok {
            return Err(err);
        }
        return Ok(serde_json::from_str(&out).unwrap_or(serde_json::Value::Null));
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
        "{method} {path} HTTP/1.1\r\nHost: {address}\r\nX-API-Key: {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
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
    fn encodes_ids() {
        assert_eq!(encode("abcd-1234"), "abcd-1234");
        assert_eq!(encode("a b/c"), "a%20b%2Fc");
    }
}
