//! Android phones over USB debugging (ADB).
//!
//! A phone shows up as an MTP-style location (`mtp://loaf/<hex of
//! "/adb/<serial>">/…`), so browsing, copying, renaming and deleting reuse
//! the MTP views and operations. Only the transport differs: the calls in
//! `native` that would go to KDE's MTP daemon come here for these devices.

use crate::device_page::{Battery, State, Storage};
use crate::fsops::Monitor;
use crate::message::{Message, MessageKey};
use crate::util;
use std::ffi::CStr;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};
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

const PROGRESS_TAIL_BYTES: usize = 16;
const MAX_PTY_CAPTURE_BYTES: usize = 64 * 1024;

/// Parses the latest `[NN%]` transfer marker emitted by `adb pull`/`push`.
pub fn parse_transfer_progress(chunk: &str) -> Option<u8> {
    let bytes = chunk.as_bytes();
    let mut end = bytes.len();
    while end >= 2 {
        let rel_close = bytes[..end].windows(2).rposition(|w| w == b"%]")?;
        let mut i = rel_close;
        while i > 0 && bytes[i - 1].is_ascii_digit() {
            i -= 1;
        }
        let digits_start = i;
        while i > 0 && bytes[i - 1].is_ascii_whitespace() {
            i -= 1;
        }
        if digits_start < rel_close && i > 0 && bytes[i - 1] == b'[' {
            if let Ok(pct) = chunk[digits_start..rel_close].parse::<u8>() {
                if pct <= 100 {
                    return Some(pct);
                }
            }
        }
        end = rel_close;
    }
    None
}

fn strip_ansi_escapes(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0x1b && i + 1 < bytes.len() && bytes[i + 1] == b'[' {
            i += 2;
            while i < bytes.len() && !(0x40..=0x7e).contains(&bytes[i]) {
                i += 1;
            }
            if i < bytes.len() {
                i += 1;
            }
            continue;
        }
        let ch = input[i..].chars().next().unwrap_or('\u{FFFD}');
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn extract_pty_error_text(raw: &str) -> String {
    let clean = strip_ansi_escapes(raw);
    clean
        .split(['\r', '\n'])
        .map(str::trim)
        .rfind(|line| {
            !line.is_empty() && !(line.starts_with('[') && parse_transfer_progress(line).is_some())
        })
        .unwrap_or("adb failed")
        .trim_start_matches("adb: error: ")
        .to_string()
}

fn feed_progress_window(tail: &mut String, chunk: &str, on_pct: &mut impl FnMut(u8)) {
    if chunk.is_empty() {
        return;
    }
    let mut window = String::with_capacity(tail.len() + chunk.len());
    window.push_str(tail);
    window.push_str(chunk);
    if let Some(pct) = parse_transfer_progress(&window) {
        on_pct(pct);
    }
    if window.len() > PROGRESS_TAIL_BYTES {
        let mut start = window.len() - PROGRESS_TAIL_BYTES;
        while start < window.len() && !window.is_char_boundary(start) {
            start += 1;
        }
        tail.clear();
        tail.push_str(&window[start..]);
    } else {
        *tail = window;
    }
}

fn open_pty_pair() -> Option<(OwnedFd, OwnedFd)> {
    unsafe {
        let master_raw = libc::posix_openpt(libc::O_RDWR | libc::O_NOCTTY | libc::O_CLOEXEC);
        if master_raw < 0 {
            return None;
        }
        let master = OwnedFd::from_raw_fd(master_raw);
        if libc::grantpt(master.as_raw_fd()) != 0 || libc::unlockpt(master.as_raw_fd()) != 0 {
            return None;
        }
        let mut name_buf = [0 as libc::c_char; 256];
        if libc::ptsname_r(master.as_raw_fd(), name_buf.as_mut_ptr(), name_buf.len()) != 0 {
            return None;
        }
        let slave_name = CStr::from_ptr(name_buf.as_ptr());
        let slave_raw = libc::open(
            slave_name.as_ptr(),
            libc::O_RDWR | libc::O_NOCTTY | libc::O_CLOEXEC,
        );
        if slave_raw < 0 {
            return None;
        }
        let slave = OwnedFd::from_raw_fd(slave_raw);
        let ws = libc::winsize {
            ws_row: 24,
            ws_col: 240,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };
        libc::ioctl(slave.as_raw_fd(), libc::TIOCSWINSZ, &ws);
        let mut tio: libc::termios = std::mem::zeroed();
        if libc::tcgetattr(slave.as_raw_fd(), &mut tio) == 0 {
            tio.c_lflag &= !libc::ECHO;
            tio.c_oflag &= !libc::ONLCR;
            libc::tcsetattr(slave.as_raw_fd(), libc::TCSANOW, &tio);
        }
        let flags = libc::fcntl(master.as_raw_fd(), libc::F_GETFL, 0);
        if flags >= 0 {
            libc::fcntl(master.as_raw_fd(), libc::F_SETFL, flags | libc::O_NONBLOCK);
        }
        Some((master, slave))
    }
}

fn run_pty_with_progress(
    bin: &Path,
    args: &[&str],
    mon: &dyn Monitor,
    mut on_pct: impl FnMut(u8),
) -> Result<(), String> {
    let Some((master, slave)) = open_pty_pair() else {
        let mut cmd = Command::new(bin);
        cmd.args(args);
        let (ok, _, err) = util::run_capture(cmd, None);
        return if ok {
            Ok(())
        } else {
            Err(extract_pty_error_text(&err))
        };
    };

    let slave_raw = slave.as_raw_fd();
    let mut cmd = Command::new(bin);
    cmd.args(args)
        .env("LC_ALL", "C")
        .env("LANG", "C")
        .env("TERM", "xterm-256color")
        .stdin(Stdio::null());
    // Attach the child to the PTY slave in its own session so adb enables live
    // `[NN%]` updates and cancellation can kill the entire process group.
    unsafe {
        cmd.pre_exec(move || {
            libc::setsid();
            libc::ioctl(slave_raw, libc::TIOCSCTTY, 0);
            if libc::dup2(slave_raw, libc::STDOUT_FILENO) < 0
                || libc::dup2(slave_raw, libc::STDERR_FILENO) < 0
            {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    drop(slave);

    let mut output_all = String::new();
    let mut tail = String::new();
    let mut pty_eof = false;
    let mut buf = [0u8; 4096];

    let mut drain = |output_all: &mut String, tail: &mut String, pty_eof: &mut bool| loop {
        let n = unsafe {
            libc::read(
                master.as_raw_fd(),
                buf.as_mut_ptr().cast::<libc::c_void>(),
                buf.len(),
            )
        };
        if n > 0 {
            let chunk = String::from_utf8_lossy(&buf[..n as usize]);
            output_all.push_str(&chunk);
            if output_all.len() > MAX_PTY_CAPTURE_BYTES {
                let mut cut = output_all.len() - MAX_PTY_CAPTURE_BYTES;
                while cut < output_all.len() && !output_all.is_char_boundary(cut) {
                    cut += 1;
                }
                output_all.drain(..cut);
            }
            feed_progress_window(tail, &chunk, &mut on_pct);
        } else if n == 0 {
            *pty_eof = true;
            break;
        } else {
            let err = std::io::Error::last_os_error();
            match err.raw_os_error() {
                Some(libc::EINTR) => continue,
                Some(libc::EAGAIN) => break,
                _ => {
                    *pty_eof = true;
                    break;
                }
            }
        }
    };

    let mut exit_status = None;
    while !pty_eof && exit_status.is_none() {
        if mon.cancelled() {
            let pid = child.id() as libc::pid_t;
            if pid > 0 {
                unsafe {
                    libc::kill(-pid, libc::SIGKILL);
                }
            }
            let _ = child.kill();
            let _ = child.wait();
            drain(&mut output_all, &mut tail, &mut pty_eof);
            return Err(Message::key(MessageKey::ArchiveErrorCancelled).to_string());
        }
        let mut pfd = libc::pollfd {
            fd: master.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        unsafe {
            libc::poll(&mut pfd, 1, 100);
        }
        drain(&mut output_all, &mut tail, &mut pty_eof);
        if let Ok(Some(status)) = child.try_wait() {
            exit_status = Some(status);
        }
    }
    let status = match exit_status {
        Some(s) => s,
        None => child.wait().map_err(|e| e.to_string())?,
    };
    drain(&mut output_all, &mut tail, &mut pty_eof);

    if status.success() {
        Ok(())
    } else {
        Err(extract_pty_error_text(&output_all))
    }
}

/// Downloads a single file from an ADB phone with live progress and cancel.
pub fn pull_with_progress(
    url: &str,
    dest_local: &Path,
    total_bytes: u64,
    mon: &dyn Monitor,
) -> Result<(), String> {
    let (serial, loc) = parse(url)?;
    let remote = phone_path(&loc).ok_or("Choose a file first")?;
    let bin = adb().ok_or("adb isn't installed")?;
    let dest_str = dest_local
        .to_str()
        .ok_or_else(|| Message::key(MessageKey::MtpErrorInvalidUtf8).to_string())?;
    let mut reported = 0u64;
    run_pty_with_progress(
        &bin,
        &["-s", &serial, "pull", "-a", &remote, dest_str],
        mon,
        |pct| {
            if total_bytes > 0 {
                let target = ((u128::from(total_bytes) * u128::from(pct)) / 100) as u64;
                if target > reported {
                    mon.advance(target - reported, dest_local);
                    reported = target;
                }
            }
        },
    )?;
    if total_bytes > reported {
        mon.advance(total_bytes - reported, dest_local);
    }
    Ok(())
}

/// Uploads a single local file to an ADB phone with live progress and cancel.
pub fn push_with_progress(
    src_local: &Path,
    url: &str,
    total_bytes: u64,
    mon: &dyn Monitor,
) -> Result<(), String> {
    let (serial, loc) = parse(url)?;
    let remote = phone_path(&loc).ok_or("Choose a storage first")?;
    let bin = adb().ok_or("adb isn't installed")?;
    let src_str = src_local
        .to_str()
        .ok_or_else(|| Message::key(MessageKey::MtpErrorInvalidUtf8).to_string())?;
    let mut reported = 0u64;
    run_pty_with_progress(
        &bin,
        &["-s", &serial, "push", src_str, &remote],
        mon,
        |pct| {
            if total_bytes > 0 {
                let target = ((u128::from(total_bytes) * u128::from(pct)) / 100) as u64;
                if target > reported {
                    mon.advance(target - reported, src_local);
                    reported = target;
                }
            }
        },
    )?;
    if total_bytes > reported {
        mon.advance(total_bytes - reported, src_local);
    }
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

    #[test]
    fn parses_transfer_progress_and_strips_ansi() {
        assert_eq!(parse_transfer_progress("[ 10%] a\r[100%] b"), Some(100));
        assert_eq!(parse_transfer_progress("\r\x1b[K[5%] /sdcard/a"), Some(5));
        assert_eq!(
            parse_transfer_progress("\r\x1b[K[ 42%] /sdcard/dir/file.bin: 75%"),
            Some(42)
        );
        assert_eq!(parse_transfer_progress("[  ?%] /sdcard/a"), None);
        assert_eq!(parse_transfer_progress("1 file pulled, 0 skipped."), None);

        let mut tail = String::new();
        let mut seen = Vec::new();
        feed_progress_window(&mut tail, "\r\x1b[K[ 2", &mut |p| seen.push(p));
        feed_progress_window(&mut tail, "5%] /sdcard/x", &mut |p| seen.push(p));
        assert_eq!(seen, vec![25]);

        let raw_err = "\r\x1b[K[ 12%] /sdcard/fail.bin\r\x1b[Kadb: error: no space left\n";
        assert_eq!(extract_pty_error_text(raw_err), "no space left");
    }

    #[test]
    fn pty_transfer_reports_progress_errors_and_cancels() {
        use std::os::unix::fs::PermissionsExt;
        use std::sync::atomic::{AtomicBool, Ordering};

        let dir = std::env::temp_dir().join(format!("loaf-adb-pty-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let fake = dir.join("fake-adb");
        std::fs::write(
            &fake,
            "#!/bin/sh\n\
if ! [ -t 1 ] || ! [ -t 2 ] || [ -z \"${TERM:-}\" ] || [ \"$TERM\" = \"dumb\" ]; then\n\
  printf 'not a smart tty\\n' >&2\n\
  exit 2\n\
fi\n\
case \"$1\" in\n\
  fail)\n\
    printf '\\r\\033[K[ 12%%] /sdcard/fail.bin\\r\\033[Kadb: error: no space left\\n' >&2\n\
    exit 1\n\
    ;;\n\
  hang)\n\
    exec sleep 30\n\
    ;;\n\
esac\n\
printf '\\r\\033[K[ 2' >&2\n\
sleep 0.03\n\
printf '5%%] /sdcard/sample.bin' >&2\n\
sleep 0.03\n\
printf '\\r\\033[K[ 75%%] /sdcard/sample.bin' >&2\n\
sleep 0.03\n\
printf '\\r\\033[K[100%%] /sdcard/sample.bin\\n' >&2\n\
exit 0\n",
        )
        .unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o755)).unwrap();

        let mut percents = Vec::new();
        run_pty_with_progress(&fake, &["ok"], &crate::fsops::Silent, |p| {
            percents.push(p);
        })
        .expect("ok transfer");
        assert!(percents.contains(&25), "{percents:?}");
        assert!(percents.contains(&75), "{percents:?}");
        assert!(percents.contains(&100), "{percents:?}");

        let err = run_pty_with_progress(&fake, &["fail"], &crate::fsops::Silent, |_| {})
            .expect_err("expected failure");
        assert_eq!(err, "no space left");

        struct CancelNow(AtomicBool);
        impl Monitor for CancelNow {
            fn cancelled(&self) -> bool {
                self.0.swap(true, Ordering::Relaxed)
            }
            fn advance(&self, _: u64, _: &Path) {}
        }
        let started = std::time::Instant::now();
        let cancelled =
            run_pty_with_progress(&fake, &["hang"], &CancelNow(AtomicBool::new(false)), |_| {});
        assert!(cancelled.is_err());
        assert!(started.elapsed() < std::time::Duration::from_secs(3));

        let _ = std::fs::remove_dir_all(&dir);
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
