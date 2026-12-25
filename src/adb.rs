//! Android phones over USB debugging (ADB).
//!
//! A phone shows up as an MTP-style location (`mtp://loaf/<hex of
//! "/adb/<serial>">/…`), so browsing, copying, renaming and deleting reuse
//! the MTP views and operations. Only the transport differs: the calls in
//! `native` that would go to KDE's MTP daemon come here for these devices.

use crate::device_page::{Battery, State, Storage};
use crate::util;
use std::path::Path;
use std::process::Command;
use std::sync::Mutex;

const UDI_PREFIX: &str = "/adb/";
/// The phone's main storage, as it appears in the location.
pub const INTERNAL: &str = "Internal storage";

#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub serial: String,
    pub name: String,
}

static NAMES: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());

pub fn udi(serial: &str) -> String {
    format!("{UDI_PREFIX}{serial}")
}

/// The serial behind an ADB location's udi.
pub fn serial_of(udi: &str) -> Option<&str> {
    udi.strip_prefix(UDI_PREFIX).filter(|s| !s.is_empty())
}

pub fn is_adb_url(url: &str) -> bool {
    crate::mtp::Location::parse(url).is_some_and(|l| serial_of(l.udi()).is_some())
}

/// The phone's name, once `devices` has seen it.
pub fn known_name(serial: &str) -> Option<String> {
    NAMES
        .lock()
        .ok()?
        .iter()
        .find(|(s, _)| s == serial)
        .map(|(_, n)| n.clone())
}

fn adb() -> Option<std::path::PathBuf> {
    util::which("adb")
}

/// Whether a USB device with debugging turned on is plugged in. Checked
/// before talking to adb so its server isn't started for nothing.
fn usb_debug_device_present() -> bool {
    let Ok(entries) = std::fs::read_dir("/sys/bus/usb/devices") else {
        return false;
    };
    entries.flatten().any(|e| {
        let p = e.path();
        let read = |f: &str| std::fs::read_to_string(p.join(f)).unwrap_or_default();
        read("bInterfaceClass").trim() == "ff"
            && read("bInterfaceSubClass").trim() == "42"
            && read("bInterfaceProtocol").trim() == "01"
    })
}

fn server_running() -> bool {
    let addr = std::net::SocketAddr::from(([127, 0, 0, 1], 5037));
    std::net::TcpStream::connect_timeout(&addr, std::time::Duration::from_millis(150)).is_ok()
}

fn run(serial: &str, args: &[&str]) -> Result<String, String> {
    let bin = adb().ok_or("adb isn't installed")?;
    let mut cmd = Command::new(bin);
    cmd.args(["-s", serial]).args(args);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        Ok(out)
    } else {
        Err(err
            .lines()
            .map(str::trim)
            .rfind(|l| !l.is_empty())
            .unwrap_or("adb failed")
            .trim_start_matches("adb: error: ")
            .to_string())
    }
}

/// Quotes a value for the phone's shell.
fn sh_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

fn shell(serial: &str, script: &str) -> Result<String, String> {
    run(serial, &["shell", script])
}

/// `adb devices -l` lines: (serial, state).
fn parse_devices(out: &str) -> Vec<(String, String)> {
    out.lines()
        .skip_while(|l| !l.starts_with("List of devices"))
        .skip(1)
        .filter_map(|l| {
            let mut f = l.split_whitespace();
            Some((f.next()?.to_string(), f.next()?.to_string()))
        })
        .collect()
}

// Bound discovery only. File transfers and user operations can take much longer.
fn probe(bin: &Path, args: &[&str]) -> Option<String> {
    let mut cmd = if let Some(timeout) = util::which("timeout") {
        let mut cmd = Command::new(timeout);
        cmd.args(["--kill-after=1", "4"]).arg(bin);
        cmd
    } else {
        Command::new(bin)
    };
    cmd.args(args);
    let (ok, out, _) = util::run_capture(cmd, None);
    ok.then_some(out)
}

/// Phones ready to use. Ones still waiting for the "Allow USB debugging"
/// prompt are left out until it's accepted.
pub fn devices() -> Vec<Device> {
    let Some(bin) = adb() else {
        return vec![];
    };
    if !(server_running() || usb_debug_device_present()) {
        return vec![];
    }
    let Some(out) = probe(&bin, &["devices", "-l"]) else {
        return vec![];
    };
    parse_devices(&out)
        .into_iter()
        .filter(|(_, state)| state == "device")
        .map(|(serial, _)| {
            let name = known_name(&serial).or_else(|| {
                let script = "settings get global device_name; getprop ro.product.model";
                let out = probe(&bin, &["-s", &serial, "shell", script])?;
                let name = out
                    .lines()
                    .map(str::trim)
                    .find(|l| !l.is_empty() && *l != "null")?
                    .to_string();
                if let Ok(mut names) = NAMES.lock() {
                    if !names.iter().any(|(s, _)| *s == serial) {
                        names.push((serial.clone(), name.clone()));
                    }
                }
                Some(name)
            });
            Device {
                serial,
                name: name.unwrap_or_else(|| "Android phone".into()),
            }
        })
        .collect()
}

/// The device root of a phone, as a location.
pub fn root(serial: &str) -> Option<crate::mtp::Location> {
    let hex: String = udi(serial).bytes().map(|b| format!("{b:02x}")).collect();
    crate::mtp::Location::parse(&format!("mtp://loaf/{hex}/"))
}

pub fn state(serial: &str) -> State {
    if adb().is_none() || !(server_running() || usb_debug_device_present()) {
        return State::Unplugged;
    }
    let mut cmd = Command::new(adb().unwrap_or_default());
    cmd.args(["devices", "-l"]);
    let (_, out, _) = util::run_capture(cmd, None);
    match parse_devices(&out)
        .iter()
        .find(|(s, _)| s == serial)
        .map(|(_, state)| state.as_str())
    {
        Some("device") => State::Online,
        Some("unauthorized") => State::Unauthorized,
        Some("connecting" | "authorizing") => State::Connecting,
        Some(_) => State::Offline,
        None => State::Unplugged,
    }
}

pub fn battery(serial: &str) -> Option<Battery> {
    parse_battery(&shell(serial, "dumpsys battery").ok()?)
}

/// `dumpsys battery`: status 2 is charging, 5 is full on the charger.
fn parse_battery(out: &str) -> Option<Battery> {
    let value = |key: &str| {
        out.lines().find_map(|l| {
            let (k, v) = l.trim().split_once(':')?;
            (k == key).then(|| v.trim())
        })
    };
    Some(Battery {
        level: value("level")?.parse::<u8>().ok()?.min(100),
        charging: matches!(value("status"), Some("2" | "5")),
    })
}

/// Size of the phone's own storage and any memory cards.
pub fn storages(serial: &str) -> Vec<Storage> {
    let out = shell(serial, "df -k /sdcard /storage/* 2>/dev/null; true").unwrap_or_default();
    parse_df(&out)
}

/// `df -k` lines: filesystem, 1K blocks, used, available, use%, mount point.
fn parse_df(out: &str) -> Vec<Storage> {
    let mut found: Vec<Storage> = Vec::new();
    for line in out.lines() {
        let f: Vec<&str> = line.split_whitespace().collect();
        let [_, total, _, free, _, mount] = f[..] else {
            continue;
        };
        let (Ok(total), Ok(free)) = (total.parse::<u64>(), free.parse::<u64>()) else {
            continue;
        };
        let name = if mount == "/sdcard" || mount.starts_with("/storage/emulated") {
            INTERNAL
        } else if let Some(card) = mount.strip_prefix("/storage/").filter(|c| *c != "self") {
            card
        } else {
            continue;
        };
        if total == 0 || found.iter().any(|s| s.name == name) {
            continue;
        }
        found.push(Storage {
            name: name.to_string(),
            total: total * 1024,
            // Blocks Android keeps for itself count as used: they aren't free.
            used: total.saturating_sub(free) * 1024,
        });
    }
    found
}

/// Where a location points on the phone, or None at the device root.
fn phone_path(loc: &crate::mtp::Location) -> Option<String> {
    let storage = loc.storage()?;
    let base = if storage == INTERNAL {
        "/sdcard".to_string()
    } else {
        format!("/storage/{storage}")
    };
    let mut p = base;
    for d in loc.dirs() {
        p.push('/');
        p.push_str(d);
    }
    Some(p)
}

fn parse(url: &str) -> Result<(String, crate::mtp::Location), String> {
    let loc = crate::mtp::Location::parse(url).ok_or("Not a phone location")?;
    let serial = serial_of(loc.udi()).ok_or("Not an ADB phone")?.to_string();
    Ok((serial, loc))
}

/// One `stat` line: `type|size|mtime|name`.
fn parse_stat_line(line: &str) -> Option<(String, bool, u64, i64)> {
    let mut parts = line.splitn(4, '|');
    let kind = parts.next()?;
    let size = parts.next()?.parse().ok()?;
    let modified = parts.next()?.parse().ok()?;
    let name = parts.next()?.to_string();
    if name.is_empty() || name == "." || name == ".." {
        return None;
    }
    Some((name, kind == "directory", size, modified))
}

/// Listing in the JSON shape `mtp::decode_entries` reads.
pub fn list_json(url: &str) -> String {
    let result = (|| -> Result<Vec<serde_json::Value>, String> {
        let (serial, loc) = parse(url)?;
        let Some(path) = phone_path(&loc) else {
            // The device root: its storages.
            let mut out = vec![
                serde_json::json!({ "name": INTERNAL, "is_dir": true, "size": 0, "modified": 0 }),
            ];
            let vols = shell(&serial, "ls /storage").unwrap_or_default();
            for v in vols.split_whitespace() {
                if v != "emulated" && v != "self" {
                    out.push(
                        serde_json::json!({ "name": v, "is_dir": true, "size": 0, "modified": 0 }),
                    );
                }
            }
            return Ok(out);
        };
        let script = format!(
            "cd {} || exit 1; stat -L -c '%F|%s|%Y|%n' -- * .[!.]* ..?* 2>/dev/null; true",
            sh_quote(&path)
        );
        let out = shell(&serial, &script)?;
        Ok(out
            .lines()
            .filter_map(parse_stat_line)
            .map(|(name, is_dir, size, modified)| {
                serde_json::json!({ "name": name, "is_dir": is_dir, "size": if is_dir { 0 } else { size }, "modified": modified })
            })
            .collect())
    })();
    match result {
        Ok(entries) => serde_json::json!({ "entries": entries }).to_string(),
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    }
}

fn op_reply(r: Result<(), String>) -> String {
    match r {
        Ok(()) => serde_json::json!({ "ok": true }).to_string(),
        Err(e) => serde_json::json!({ "ok": false, "error": e }).to_string(),
    }
}

/// The operations `mtp_ops` asks for, in its reply shapes.
pub fn operation_json(action: &str, url: &str, argument: &str) -> String {
    let (serial, loc) = match parse(url) {
        Ok(v) => v,
        Err(e) => return serde_json::json!({ "error": e }).to_string(),
    };
    let path = phone_path(&loc);
    match action {
        "stat" => {
            let Some(path) = path else {
                return serde_json::json!({ "exists": true, "name": "Phone", "is_dir": true, "size": 0, "modified": 0 }).to_string();
            };
            let script = format!(
                "stat -L -c '%F|%s|%Y|%n' -- {} 2>/dev/null; true",
                sh_quote(&path)
            );
            match shell(&serial, &script) {
                Ok(out) => match out.lines().find_map(parse_stat_line) {
                    Some((_, is_dir, size, modified)) => serde_json::json!({
                        "exists": true,
                        "name": loc.title(),
                        "is_dir": is_dir,
                        "size": size,
                        "modified": modified,
                    })
                    .to_string(),
                    None => serde_json::json!({ "exists": false }).to_string(),
                },
                Err(e) => serde_json::json!({ "error": e }).to_string(),
            }
        }
        "mkdir" => op_reply((|| {
            let p = path.ok_or("Choose a storage first")?;
            shell(
                &serial,
                &format!("mkdir -- {}", sh_quote(&format!("{p}/{argument}"))),
            )
            .map(|_| ())
        })()),
        "rename" => op_reply((|| {
            let p = path.ok_or("The phone itself can't be renamed")?;
            let parent = Path::new(&p).parent().ok_or("Nothing to rename")?;
            let target = parent.join(argument);
            shell(
                &serial,
                &format!(
                    "mv -n -- {} {}",
                    sh_quote(&p),
                    sh_quote(&target.to_string_lossy())
                ),
            )
            .map(|_| ())
        })()),
        "delete" => op_reply((|| {
            let p = path.ok_or("The phone itself can't be deleted")?;
            if loc.dirs().is_empty() {
                return Err("A storage can't be deleted".into());
            }
            shell(&serial, &format!("rm -rf -- {}", sh_quote(&p))).map(|_| ())
        })()),
        "download" => op_reply((|| {
            let p = path.ok_or("Choose a file first")?;
            run(&serial, &["pull", "-a", &p, argument]).map(|_| ())
        })()),
        "upload" => op_reply((|| {
            // `url` is the file to create; `argument` the local file.
            let p = path.ok_or("Choose a storage first")?;
            run(&serial, &["push", argument, &p]).map(|_| ())
        })()),
        other => serde_json::json!({ "error": format!("Unknown operation: {other}") }).to_string(),
    }
}

/// Sends files and folders to the phone's Download folder.
pub fn send_files(serial: &str, paths: &[String]) -> Result<(), String> {
    for p in paths {
        if !Path::new(p).exists() {
            return Err(format!("File not found: {p}"));
        }
        run(serial, &["push", p, "/sdcard/Download/"])?;
    }
    // Let the phone's gallery and file apps see them right away.
    let _ = shell(
        serial,
        "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download >/dev/null 2>&1; true",
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_device_lists() {
        let out = "* daemon started successfully\nList of devices attached\n00170158Q001792        device usb:7-1 product:AsteroidsPro model:A059P\nZY22 unauthorized usb:1-2\n\n";
        assert_eq!(
            parse_devices(out),
            vec![
                ("00170158Q001792".to_string(), "device".to_string()),
                ("ZY22".to_string(), "unauthorized".to_string())
            ]
        );
    }

    #[test]
    fn reads_battery() {
        let out = "Current Battery Service state:\n  AC powered: false\n  USB powered: true\n  status: 2\n  level: 73\n  scale: 100\n";
        assert_eq!(
            parse_battery(out),
            Some(Battery {
                level: 73,
                charging: true
            })
        );
        assert_eq!(parse_battery(""), None);
    }

    #[test]
    fn reads_storage_sizes() {
        let out = "Filesystem 1K-blocks Used Available Use% Mounted on\n\
/dev/fuse 1000 300 600 34% /storage/emulated\n\
/dev/fuse 1000 300 600 34% /storage/emulated\n\
/dev/fuse 500 100 400 20% /storage/1A2B-3C4D\n\
tmpfs 90 0 90 0% /storage/self\n";
        let found = parse_df(out);
        assert_eq!(found.len(), 2);
        assert_eq!(found[0].name, INTERNAL);
        assert_eq!((found[0].total, found[0].used), (1000 * 1024, 400 * 1024));
        assert_eq!(found[1].name, "1A2B-3C4D");
    }

    #[test]
    fn reads_stat_lines() {
        assert_eq!(
            parse_stat_line("directory|3452|1749552109|DCIM"),
            Some(("DCIM".to_string(), true, 3452, 1749552109))
        );
        assert_eq!(
            parse_stat_line("regular file|12|1|a|b.txt"),
            Some(("a|b.txt".to_string(), false, 12, 1))
        );
        assert_eq!(parse_stat_line("directory|0|0|.."), None);
    }

    #[test]
    fn locations_map_to_phone_paths() {
        let root = crate::mtp::Location::parse(&format!(
            "mtp://loaf/{}/",
            udi("ABC")
                .bytes()
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
        ))
        .expect("root");
        assert_eq!(serial_of(root.udi()), Some("ABC"));
        assert_eq!(phone_path(&root), None);
        let dcim = root.child(INTERNAL).and_then(|l| l.child("DCIM")).unwrap();
        assert_eq!(phone_path(&dcim).as_deref(), Some("/sdcard/DCIM"));
        let sd = root.child("1A2B-3C4D").unwrap();
        assert_eq!(phone_path(&sd).as_deref(), Some("/storage/1A2B-3C4D"));
        assert_eq!(sh_quote("it's"), "'it'\\''s'");
    }
}

#[cfg(test)]
mod live_check {
    /// With a phone plugged in and USB debugging allowed:
    /// `cargo test live_adb -- --ignored --nocapture`. Touches only
    /// /sdcard/Download/.loaf-adb-check, which it removes again.
    #[test]
    #[ignore]
    fn live_adb_round_trip() {
        let dev = super::devices().into_iter().next().expect("a phone");
        println!("phone: {} ({})", dev.name, dev.serial);
        let hex: String = super::udi(&dev.serial)
            .bytes()
            .map(|b| format!("{b:02x}"))
            .collect();
        let root = format!("mtp://loaf/{hex}/");
        let loc = crate::mtp::Location::parse(&root).unwrap();
        let top = crate::mtp::list(&loc).expect("root lists");
        assert!(top.iter().any(|e| e.name == super::INTERNAL));
        let internal = loc.child(super::INTERNAL).unwrap();
        let entries = crate::mtp::list(&internal).expect("internal lists");
        println!("{} entries in internal storage", entries.len());
        assert!(entries.iter().any(|e| e.name == "Download" && e.is_dir));
        let download = internal.child("Download").unwrap();
        let made = crate::mtp_ops::mkdir(&download.url(), ".loaf-adb-check").expect("mkdir");
        let dir = crate::mtp::Location::parse(&made).unwrap();
        let tmp = std::env::temp_dir().join("loaf adb [check].txt");
        std::fs::write(&tmp, b"hello").unwrap();
        let file = dir.child("loaf adb [check].txt").unwrap();
        let up = crate::native::mtp_operation_json("upload", &file.url(), tmp.to_str().unwrap());
        assert!(up.contains("\"ok\":true"), "{up}");
        let meta = crate::mtp_ops::metadata(&file.url())
            .unwrap()
            .expect("exists");
        assert_eq!(meta.size, 5);
        let renamed = crate::mtp_ops::rename(&file.url(), "renamed.txt").expect("rename");
        let back = std::env::temp_dir().join("loaf-adb-back.txt");
        let down = crate::native::mtp_operation_json("download", &renamed, back.to_str().unwrap());
        assert!(down.contains("\"ok\":true"), "{down}");
        assert_eq!(std::fs::read(&back).unwrap(), b"hello");
        let del = crate::native::mtp_operation_json("delete", &made, "");
        assert!(del.contains("\"ok\":true"), "{del}");
        assert!(crate::mtp_ops::metadata(&made).unwrap().is_none());
        let _ = std::fs::remove_file(tmp);
        let _ = std::fs::remove_file(back);
    }
}
