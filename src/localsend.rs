//! LocalSend integration: find LocalSend devices on the local network and
//! send files to them over the LocalSend protocol (v2). Loaf only sends; it
//! announces itself while looking and never listens for incoming files.

use crate::fsops::Monitor;
use crate::util;
use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

const MULTICAST: Ipv4Addr = Ipv4Addr::new(224, 0, 0, 167);
const PORT: u16 = 53317;
const API: &str = "/api/localsend/v2";

#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub alias: String,
    pub device_type: String,
    pub fingerprint: String,
    /// `http(s)://ip:port`, which is also the id the UI sends back.
    pub base_url: String,
}

fn hostname() -> String {
    std::fs::read_to_string("/proc/sys/kernel/hostname")
        .map(|s| s.trim().to_string())
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Linux".into())
}

/// The certificate Loaf shows LocalSend receivers. LocalSend apps ask the
/// sender for one during the TLS handshake and silently stall without it;
/// its SHA-256 is the fingerprint Loaf announces. Made once with `openssl`
/// and kept, so receivers that remember senders recognise Loaf next time.
struct Identity {
    cert: PathBuf,
    key: PathBuf,
    fingerprint: String,
}

fn identity() -> Option<&'static Identity> {
    static ID: std::sync::OnceLock<Option<Identity>> = std::sync::OnceLock::new();
    ID.get_or_init(load_identity).as_ref()
}

fn load_identity() -> Option<Identity> {
    use std::os::unix::fs::PermissionsExt;
    let dir = util::data_home().join("loaf/localsend");
    let cert = dir.join("cert.pem");
    let key = dir.join("key.pem");
    let openssl = util::which("openssl")?;
    if !(cert.is_file() && key.is_file()) {
        std::fs::create_dir_all(&dir).ok()?;
        let mut cmd = Command::new(&openssl);
        cmd.args([
            "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
        ])
        .args(["-subj", "/CN=Loaf", "-keyout"])
        .arg(&key)
        .arg("-out")
        .arg(&cert);
        if !util::run_capture(cmd, None).0 {
            return None;
        }
        let _ = std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o600));
    }
    let mut cmd = Command::new(&openssl);
    cmd.args(["x509", "-noout", "-fingerprint", "-sha256", "-in"])
        .arg(&cert);
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return None;
    }
    let fingerprint: String = out
        .split_once('=')?
        .1
        .trim()
        .chars()
        .filter(|c| *c != ':')
        .collect::<String>()
        .to_uppercase();
    (fingerprint.len() == 64).then_some(Identity {
        cert,
        key,
        fingerprint,
    })
}

/// The certificate's fingerprint, or a per-run random one when `openssl`
/// is missing, so Loaf can still tell its own announcement apart.
fn own_fingerprint() -> &'static str {
    static FP: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    if let Some(id) = identity() {
        return &id.fingerprint;
    }
    FP.get_or_init(|| {
        let mut bytes = [0u8; 16];
        if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
            use std::io::Read;
            let _ = f.read_exact(&mut bytes);
        }
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    })
}

/// What Loaf says about itself, in announcements and upload requests.
fn own_info(announce: bool) -> serde_json::Value {
    serde_json::json!({
        "alias": format!("Loaf on {}", hostname()),
        "version": "2.1",
        "deviceModel": "Loaf",
        "deviceType": "desktop",
        "fingerprint": own_fingerprint(),
        "port": PORT,
        "protocol": "http",
        "download": false,
        "announce": announce,
    })
}

/// A device from one announcement or reply, if it is someone else.
fn parse_announcement(data: &[u8], from: SocketAddr) -> Option<Device> {
    let v: serde_json::Value = serde_json::from_slice(data).ok()?;
    let fingerprint = v.get("fingerprint")?.as_str()?.to_string();
    if fingerprint == own_fingerprint() {
        return None;
    }
    let alias = v.get("alias")?.as_str()?.to_string();
    let port = v
        .get("port")
        .and_then(|p| p.as_u64())
        .unwrap_or(PORT as u64);
    let protocol = match v.get("protocol").and_then(|p| p.as_str()) {
        Some("http") => "http",
        _ => "https",
    };
    Some(Device {
        alias,
        device_type: v
            .get("deviceType")
            .and_then(|t| t.as_str())
            .unwrap_or("desktop")
            .to_string(),
        fingerprint,
        base_url: format!("{protocol}://{}:{port}", from.ip()),
    })
}

/// A UDP socket on the LocalSend port that shares it with a LocalSend app
/// running on this machine.
fn bind_shared() -> std::io::Result<UdpSocket> {
    use std::os::fd::FromRawFd;
    unsafe {
        let fd = libc::socket(libc::AF_INET, libc::SOCK_DGRAM | libc::SOCK_CLOEXEC, 0);
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        let socket = UdpSocket::from_raw_fd(fd);
        let one: libc::c_int = 1;
        for opt in [libc::SO_REUSEADDR, libc::SO_REUSEPORT] {
            libc::setsockopt(
                fd,
                libc::SOL_SOCKET,
                opt,
                &one as *const _ as *const libc::c_void,
                std::mem::size_of::<libc::c_int>() as libc::socklen_t,
            );
        }
        let addr = libc::sockaddr_in {
            sin_family: libc::AF_INET as libc::sa_family_t,
            sin_port: PORT.to_be(),
            sin_addr: libc::in_addr { s_addr: 0 },
            sin_zero: [0; 8],
        };
        if libc::bind(
            fd,
            &addr as *const _ as *const libc::sockaddr,
            std::mem::size_of::<libc::sockaddr_in>() as libc::socklen_t,
        ) != 0
        {
            return Err(std::io::Error::last_os_error());
        }
        Ok(socket)
    }
}

/// Answers `POST /register` while discovery runs: that is how LocalSend
/// apps reply to an announcement before falling back to UDP. Skipped when
/// the port is taken, such as by a LocalSend app on this machine.
fn serve_register(port: u16, until: Instant, found: std::sync::mpsc::Sender<Device>) {
    use std::io::{Read, Write};
    let Ok(listener) = std::net::TcpListener::bind(("0.0.0.0", port)) else {
        return;
    };
    if listener.set_nonblocking(true).is_err() {
        return;
    }
    let reply = own_info(false).to_string();
    while Instant::now() < until {
        let Ok((mut stream, from)) = listener.accept() else {
            std::thread::sleep(Duration::from_millis(50));
            continue;
        };
        let _ = stream.set_nonblocking(false);
        let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
        let mut req = Vec::new();
        let mut buf = [0u8; 4096];
        // Headers, then as much body as Content-Length says.
        while req.len() < 64 * 1024 {
            let Ok(n) = stream.read(&mut buf) else { break };
            if n == 0 {
                break;
            }
            req.extend_from_slice(&buf[..n]);
            if let Some(split) = find_body(&req) {
                let head = String::from_utf8_lossy(&req[..split]).to_lowercase();
                let len = head
                    .lines()
                    .find_map(|l| l.strip_prefix("content-length:"))
                    .and_then(|v| v.trim().parse::<usize>().ok())
                    .unwrap_or(0);
                if req.len() >= split + len {
                    break;
                }
            }
        }
        let is_register = req.starts_with(format!("POST {API}/register").as_bytes());
        let device = find_body(&req)
            .filter(|_| is_register)
            .and_then(|split| parse_announcement(&req[split..], from));
        let (status, body) = if is_register {
            ("200 OK", reply.as_str())
        } else {
            ("404 Not Found", "")
        };
        let _ = write!(
            stream,
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        if let Some(device) = device {
            let _ = found.send(device);
        }
    }
}

/// Where the body starts: just past the blank line after the headers.
fn find_body(req: &[u8]) -> Option<usize> {
    req.windows(4).position(|w| w == b"\r\n\r\n").map(|i| i + 4)
}

/// Asks one host that has the LocalSend port open who it is.
fn probe(ip: Ipv4Addr) -> Option<Device> {
    for scheme in ["https", "http"] {
        let url = format!("{scheme}://{ip}:{PORT}{API}/info");
        if let Ok((body, 200)) = curl(&["--max-time", "2", &url], None) {
            let mut device = parse_announcement(body.as_bytes(), SocketAddr::from((ip, PORT)))?;
            device.base_url = format!("{scheme}://{ip}:{PORT}");
            return Some(device);
        }
    }
    None
}

/// Finds LocalSend devices by trying the LocalSend port on every address of
/// the local networks (/24 around each of this machine's addresses). Needs
/// nothing to reach this machine, so it works behind a firewall.
fn scan_subnets(own: &[Ipv4Addr], found: std::sync::mpsc::Sender<Device>) {
    let mut targets: Vec<Ipv4Addr> = Vec::new();
    for ip in own.iter().filter(|ip| ip.is_private()) {
        let o = ip.octets();
        for host in 1..=254u8 {
            let t = Ipv4Addr::new(o[0], o[1], o[2], host);
            if !own.contains(&t) && !targets.contains(&t) {
                targets.push(t);
            }
        }
    }
    let targets = std::sync::Arc::new(std::sync::Mutex::new(targets));
    let workers: Vec<_> = (0..64)
        .map(|_| {
            let targets = targets.clone();
            let found = found.clone();
            std::thread::spawn(move || {
                while let Some(ip) = targets.lock().ok().and_then(|mut t| t.pop()) {
                    let addr = SocketAddr::from((ip, PORT));
                    if std::net::TcpStream::connect_timeout(&addr, Duration::from_millis(400))
                        .is_ok()
                    {
                        if let Some(device) = probe(ip) {
                            let _ = found.send(device);
                        }
                    }
                }
            })
        })
        .collect();
    for w in workers {
        let _ = w.join();
    }
}

/// This machine's own addresses on the local network.
fn own_addresses() -> Vec<Ipv4Addr> {
    crate::netaddr::usable_addresses()
        .into_iter()
        .filter(|a| a.kind == "lan")
        .map(|a| a.ip)
        .collect()
}

/// Finds LocalSend devices on the local network within about `wait`: it
/// announces Loaf over multicast, answers devices that register back, and
/// scans the local network for the LocalSend port, all at once. Devices on
/// this machine itself (such as NectarLink's LocalSend receiver) are left out.
pub fn discover(wait: Duration) -> Vec<Device> {
    let own = own_addresses();
    let mut found = discover_with(PORT, wait, &own, true);
    found.retain(|d| {
        let host = d.base_url.rsplit_once(':').map(|(h, _)| h).unwrap_or("");
        let ip = host
            .rsplit('/')
            .next()
            .and_then(|h| h.parse::<Ipv4Addr>().ok());
        !ip.is_some_and(|ip| ip.is_loopback() || own.contains(&ip))
    });
    found
}

fn discover_with(port: u16, wait: Duration, own: &[Ipv4Addr], scan: bool) -> Vec<Device> {
    let start = Instant::now();
    let (tx, rx) = std::sync::mpsc::channel();
    let mut helpers = Vec::new();
    {
        let tx = tx.clone();
        helpers.push(std::thread::spawn(move || {
            serve_register(port, start + wait, tx)
        }));
    }
    if scan {
        let tx = tx.clone();
        let own = own.to_vec();
        helpers.push(std::thread::spawn(move || scan_subnets(&own, tx)));
    }
    if let Ok(socket) = bind_shared() {
        if socket
            .join_multicast_v4(&MULTICAST, &Ipv4Addr::UNSPECIFIED)
            .is_ok()
        {
            let _ = socket.set_multicast_loop_v4(true);
            let announce = own_info(true).to_string();
            let target = SocketAddr::from((MULTICAST, PORT));
            let _ = socket.send_to(announce.as_bytes(), target);
            let mut resent = false;
            let mut buf = [0u8; 8192];
            while let Some(left) = wait.checked_sub(start.elapsed()) {
                if !resent && start.elapsed() > wait / 2 {
                    // A second announcement catches devices that missed the first.
                    let _ = socket.send_to(announce.as_bytes(), target);
                    resent = true;
                }
                let _ = socket.set_read_timeout(Some(
                    left.min(Duration::from_millis(250))
                        .max(Duration::from_millis(1)),
                ));
                if let Ok((n, from)) = socket.recv_from(&mut buf) {
                    if let Some(device) = parse_announcement(&buf[..n], from) {
                        let _ = tx.send(device);
                    }
                }
            }
            let _ = socket.leave_multicast_v4(&MULTICAST, &Ipv4Addr::UNSPECIFIED);
        }
    }
    drop(tx);
    for helper in helpers {
        let _ = helper.join();
    }
    let mut found: Vec<Device> = Vec::new();
    for device in rx {
        if let Some(known) = found
            .iter_mut()
            .find(|d| d.fingerprint == device.fingerprint)
        {
            *known = device;
        } else {
            found.push(device);
        }
    }
    found.sort_by_key(|d| d.alias.to_lowercase());
    found
}

pub fn devices_json(devices: &[Device]) -> String {
    serde_json::Value::Array(
        devices
            .iter()
            .map(|d| {
                serde_json::json!({
                    "id": d.base_url,
                    "name": d.alias,
                    "type": d.device_type,
                })
            })
            .collect(),
    )
    .to_string()
}

/// Every file to send with the name the receiver should save it under:
/// folders go recursively, keeping their own name as the top folder.
fn collect_files(paths: &[String]) -> Vec<(PathBuf, String)> {
    fn walk(dir: &Path, prefix: &str, out: &mut Vec<(PathBuf, String)>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        let mut entries: Vec<_> = entries.flatten().collect();
        entries.sort_by_key(|e| e.file_name());
        for entry in entries {
            let name = format!("{prefix}/{}", entry.file_name().to_string_lossy());
            let path = entry.path();
            match entry.file_type() {
                Ok(t) if t.is_dir() => walk(&path, &name, out),
                Ok(t) if t.is_file() => out.push((path, name)),
                _ => {}
            }
        }
    }
    let mut out = Vec::new();
    for p in paths {
        let path = PathBuf::from(p);
        let Some(name) = path.file_name().map(|n| n.to_string_lossy().into_owned()) else {
            continue;
        };
        if path.is_dir() {
            walk(&path, &name, &mut out);
        } else if path.is_file() {
            out.push((path, name));
        }
    }
    out
}

/// The `prepare-upload` body for these files, with ids `0`, `1`, ...
fn prepare_body(files: &[(PathBuf, String)]) -> serde_json::Value {
    let mut map = serde_json::Map::new();
    for (i, (path, name)) in files.iter().enumerate() {
        let size = std::fs::metadata(path).map(|m| m.len()).unwrap_or(0);
        let id = i.to_string();
        map.insert(
            id.clone(),
            serde_json::json!({
                "id": id,
                "fileName": name,
                "size": size,
                "fileType": crate::share_server::mime_for(name),
            }),
        );
    }
    let mut info = own_info(false);
    if let Some(obj) = info.as_object_mut() {
        obj.remove("announce");
    }
    serde_json::json!({ "info": info, "files": map })
}

/// What a send ended with, when it didn't go through.
#[derive(Debug, PartialEq)]
pub enum SendError {
    /// The receiver wants a PIN and none was given.
    PinNeeded,
    /// The PIN given was not the right one.
    PinWrong,
    Cancelled,
    Other(String),
}

impl std::fmt::Display for SendError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SendError::PinNeeded => write!(f, "The device asks for a PIN"),
            SendError::PinWrong => write!(f, "That PIN is not right"),
            SendError::Cancelled => write!(f, "Sending was cancelled"),
            SendError::Other(e) => write!(f, "{e}"),
        }
    }
}

impl From<String> for SendError {
    fn from(e: String) -> Self {
        SendError::Other(e)
    }
}

/// What curl reads as the request body.
enum Body<'a> {
    None,
    Bytes(&'a [u8]),
    /// Streamed in chunks, counted towards the transfer's progress.
    File(&'a Path),
}

/// A curl command with Loaf's certificate, for LocalSend's TLS.
fn curl_command() -> Result<Command, String> {
    let curl = util::which("curl").ok_or("curl is needed to send with LocalSend")?;
    let mut cmd = Command::new(curl);
    cmd.args(["-sk", "-w", "\n%{http_code}"]);
    if let Some(id) = identity() {
        cmd.arg("--cert").arg(&id.cert).arg("--key").arg(&id.key);
    }
    Ok(cmd)
}

/// Runs curl and splits its output into body and HTTP status, killing it
/// when `mon` cancels (a receiver can take minutes to accept).
fn curl_run(args: &[&str], body: Body, mon: &dyn Monitor) -> Result<(String, u16), SendError> {
    use std::io::{Read, Write};
    use std::process::Stdio;
    let mut cmd = curl_command()?;
    cmd.args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .stdin(match body {
            Body::None => Stdio::null(),
            _ => Stdio::piped(),
        });
    let mut child = cmd.spawn().map_err(|e| SendError::Other(e.to_string()))?;
    let stop = |child: &mut std::process::Child| {
        let _ = child.kill();
        let _ = child.wait();
        SendError::Cancelled
    };
    if let Some(mut stdin) = child.stdin.take() {
        match body {
            Body::Bytes(data) => {
                let _ = stdin.write_all(data);
            }
            Body::File(path) => {
                let mut file = std::fs::File::open(path)
                    .map_err(|e| SendError::Other(format!("{}: {e}", path.display())))?;
                let mut buf = vec![0u8; 256 * 1024];
                loop {
                    if mon.cancelled() {
                        drop(stdin);
                        return Err(stop(&mut child));
                    }
                    let n = match file.read(&mut buf) {
                        Ok(0) => break,
                        Ok(n) => n,
                        Err(e) => {
                            let _ = child.kill();
                            return Err(SendError::Other(format!("{}: {e}", path.display())));
                        }
                    };
                    if stdin.write_all(&buf[..n]).is_err() {
                        break;
                    }
                    mon.advance(n as u64, path);
                }
            }
            Body::None => {}
        }
    }
    loop {
        if mon.cancelled() {
            return Err(stop(&mut child));
        }
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) => std::thread::sleep(Duration::from_millis(100)),
            Err(e) => return Err(SendError::Other(e.to_string())),
        }
    }
    let mut out = String::new();
    let mut err = String::new();
    if let Some(mut o) = child.stdout.take() {
        let _ = o.read_to_string(&mut out);
    }
    if let Some(mut e) = child.stderr.take() {
        let _ = e.read_to_string(&mut err);
    }
    let (resp, code) = out.rsplit_once('\n').unwrap_or(("", out.as_str()));
    match code.trim().parse::<u16>() {
        Ok(0) | Err(_) => Err(SendError::Other(if err.trim().is_empty() {
            "The device didn't answer".to_string()
        } else {
            err.trim().to_string()
        })),
        Ok(code) => Ok((resp.to_string(), code)),
    }
}

/// Short requests that need no progress or cancelling.
fn curl(args: &[&str], stdin: Option<&[u8]>) -> Result<(String, u16), String> {
    let body = stdin.map_or(Body::None, Body::Bytes);
    curl_run(args, body, &crate::fsops::Silent).map_err(|e| e.to_string())
}

fn status_error(code: u16, pin: Option<&str>) -> SendError {
    match code {
        401 if pin.is_some() => SendError::PinWrong,
        401 => SendError::PinNeeded,
        403 => SendError::Other("The device declined the files".into()),
        409 => SendError::Other("The device is busy with another transfer".into()),
        429 => SendError::Other("Too many tries; wait a moment and try again".into()),
        _ => SendError::Other(format!("The device answered with error {code}")),
    }
}

/// How many bytes sending `paths` will move, folders counted inside.
pub fn total_bytes(paths: &[String]) -> u64 {
    collect_files(paths)
        .iter()
        .map(|(p, _)| std::fs::metadata(p).map(|m| m.len()).unwrap_or(0))
        .sum()
}

/// Sends files to a device found by `discover` or `find_device`. Waits while
/// the person on the other end accepts, then uploads each file in turn,
/// reporting bytes to `mon` and stopping when it cancels.
pub fn send_files(
    base_url: &str,
    paths: &[String],
    pin: Option<&str>,
    mon: &dyn Monitor,
) -> Result<usize, SendError> {
    if !(base_url.starts_with("http://") || base_url.starts_with("https://")) {
        return Err(SendError::Other("Unknown LocalSend device".into()));
    }
    let files = collect_files(paths);
    if files.is_empty() {
        return Err(SendError::Other("No files to share".into()));
    }
    let body = prepare_body(&files).to_string();
    let mut url = format!("{base_url}{API}/prepare-upload");
    if let Some(pin) = pin {
        url.push_str(&format!("?pin={}", encode(pin)));
    }
    let (resp, code) = curl_run(
        &[
            "--max-time",
            "300",
            "-H",
            "Content-Type: application/json",
            "--data-binary",
            "@-",
            &url,
        ],
        Body::Bytes(body.as_bytes()),
        mon,
    )?;
    if code == 204 {
        return Ok(files.len());
    }
    if code != 200 {
        return Err(status_error(code, pin));
    }
    let resp: serde_json::Value =
        serde_json::from_str(&resp).map_err(|e| SendError::Other(e.to_string()))?;
    let session = resp
        .get("sessionId")
        .and_then(|s| s.as_str())
        .ok_or_else(|| SendError::Other("The device sent no session".into()))?
        .to_string();
    let tokens = resp
        .get("files")
        .and_then(|f| f.as_object())
        .cloned()
        .unwrap_or_default();
    let cancel = || {
        let url = format!("{base_url}{API}/cancel?sessionId={}", encode(&session));
        let _ = curl(&["--max-time", "5", "-X", "POST", &url], None);
    };
    for (i, (path, _)) in files.iter().enumerate() {
        let id = i.to_string();
        // The receiver leaves out files it already has or doesn't want.
        let Some(token) = tokens.get(&id).and_then(|t| t.as_str()) else {
            let size = std::fs::metadata(path).map(|m| m.len()).unwrap_or(0);
            mon.advance(size, path);
            continue;
        };
        let url = format!(
            "{base_url}{API}/upload?sessionId={}&fileId={id}&token={}",
            encode(&session),
            encode(token)
        );
        let size = std::fs::metadata(path).map(|m| m.len()).unwrap_or(0);
        let length = format!("Content-Length: {size}");
        // `-T -` streams stdin; `--data-binary @-` would load it all first.
        let result = curl_run(
            &[
                "--connect-timeout",
                "10",
                "-X",
                "POST",
                "-H",
                "Content-Type: application/octet-stream",
                "-H",
                &length,
                "-T",
                "-",
                &url,
            ],
            Body::File(path),
            mon,
        );
        match result {
            Ok((_, 200)) => {}
            Ok((_, code)) => {
                cancel();
                return Err(status_error(code, pin));
            }
            Err(e) => {
                cancel();
                return Err(e);
            }
        }
    }
    Ok(files.len())
}

/// The device a person typed in: the number LocalSend shows under its name
/// (`#62`, the last part of its address on this network) or a full address.
pub fn find_device(input: &str) -> Result<Device, String> {
    let text = input.trim().trim_start_matches('#').trim();
    let candidates: Vec<Ipv4Addr> = if let Ok(ip) = text.parse::<Ipv4Addr>() {
        vec![ip]
    } else if let Ok(n) = text.parse::<u8>() {
        if n == 0 || n == 255 {
            return Err("Device numbers go from 1 to 254".into());
        }
        own_addresses()
            .into_iter()
            .filter(|ip| ip.is_private())
            .map(|ip| {
                let o = ip.octets();
                Ipv4Addr::new(o[0], o[1], o[2], n)
            })
            .collect()
    } else {
        return Err("Type the number LocalSend shows, like 62, or an address".into());
    };
    let own = own_addresses();
    candidates
        .into_iter()
        .filter(|ip| !own.contains(ip))
        .find_map(probe)
        .ok_or_else(|| format!("No LocalSend device answered at #{text}"))
}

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_announcements_and_skips_our_own() {
        let from: SocketAddr = "192.168.1.20:53317".parse().unwrap();
        let other = br#"{"alias":"Pixel","version":"2.1","deviceType":"mobile","fingerprint":"abc","port":53318,"protocol":"https","announce":false}"#;
        let d = parse_announcement(other, from).expect("device");
        assert_eq!(d.alias, "Pixel");
        assert_eq!(d.device_type, "mobile");
        assert_eq!(d.base_url, "https://192.168.1.20:53318");
        let own = own_info(true).to_string();
        assert!(parse_announcement(own.as_bytes(), from).is_none());
        assert!(parse_announcement(b"not json", from).is_none());
    }

    #[test]
    fn folders_keep_their_name_as_the_top_folder() {
        let root = std::env::temp_dir().join(format!("loaf-ls-{}", std::process::id()));
        std::fs::create_dir_all(root.join("Album/inner")).unwrap();
        std::fs::write(root.join("Album/a.jpg"), b"x").unwrap();
        std::fs::write(root.join("Album/inner/b.txt"), b"yy").unwrap();
        std::fs::write(root.join("single.pdf"), b"z").unwrap();
        let files = collect_files(&[
            root.join("Album").to_string_lossy().into_owned(),
            root.join("single.pdf").to_string_lossy().into_owned(),
        ]);
        let names: Vec<_> = files.iter().map(|(_, n)| n.as_str()).collect();
        assert_eq!(
            names,
            vec!["Album/a.jpg", "Album/inner/b.txt", "single.pdf"]
        );
        let body = prepare_body(&files);
        assert_eq!(body["files"]["1"]["size"], 2);
        assert_eq!(body["files"]["2"]["fileName"], "single.pdf");
        assert!(body["info"].get("announce").is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn devices_can_answer_over_http_register() {
        // The port is only free when picked and the exchange is on a clock, so
        // a busy machine can miss one round.
        assert!((0..5).any(|_| register_round()));
    }

    fn register_round() -> bool {
        use std::io::{Read, Write};
        let port = std::net::TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let finder = std::thread::spawn(move || {
            discover_with(port, Duration::from_millis(1500), &[], false)
        });
        std::thread::sleep(Duration::from_millis(400));
        let body = r#"{"alias":"Desk","fingerprint":"zzz","port":53317,"protocol":"https","deviceType":"desktop"}"#;
        let mut reply = String::new();
        if let Ok(mut stream) = std::net::TcpStream::connect(("127.0.0.1", port)) {
            let sent = write!(
                stream,
                "POST /api/localsend/v2/register HTTP/1.1\r\nContent-Length: {}\r\n\r\n{body}",
                body.len()
            );
            if sent.is_ok() {
                let _ = stream.read_to_string(&mut reply);
            }
        }
        let found = finder.join().unwrap();
        reply.starts_with("HTTP/1.1 200")
            && reply.contains("Loaf on ")
            && found
                .iter()
                .any(|d| d.alias == "Desk" && d.base_url == "https://127.0.0.1:53317")
    }

    /// Reads one HTTP request: its first line and body.
    fn read_request(stream: &mut std::net::TcpStream) -> (String, Vec<u8>) {
        use std::io::Read;
        let mut req = Vec::new();
        let mut buf = [0u8; 65536];
        loop {
            let n = stream.read(&mut buf).unwrap();
            req.extend_from_slice(&buf[..n]);
            if let Some(split) = find_body(&req) {
                let head = String::from_utf8_lossy(&req[..split]).to_lowercase();
                let len = head
                    .lines()
                    .find_map(|l| l.strip_prefix("content-length:"))
                    .and_then(|v| v.trim().parse::<usize>().ok())
                    .unwrap_or(0);
                if req.len() >= split + len {
                    let line = head.lines().next().unwrap_or("").to_string();
                    return (line, req[split..split + len].to_vec());
                }
            }
            if n == 0 {
                return (String::new(), Vec::new());
            }
        }
    }

    #[test]
    fn sends_files_to_a_receiver() {
        use std::io::Write;
        let root = std::env::temp_dir().join(format!("loaf-ls-send-{}", std::process::id()));
        std::fs::create_dir_all(root.join("Trip")).unwrap();
        std::fs::write(root.join("Trip/one.txt"), b"first").unwrap();
        std::fs::write(root.join("two.bin"), vec![7u8; 100_000]).unwrap();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let receiver = std::thread::spawn(move || {
            let mut got = Vec::new();
            for _ in 0..3 {
                let (mut stream, _) = listener.accept().unwrap();
                let (line, body) = read_request(&mut stream);
                let reply = if line.contains("/prepare-upload") {
                    let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
                    got.push(format!("prepare {}", v["files"].as_object().unwrap().len()));
                    r#"{"sessionId":"s1","files":{"0":"ta","1":"tb"}}"#.to_string()
                } else {
                    got.push(format!(
                        "upload {} {}",
                        line.split(' ').nth(1).unwrap(),
                        body.len()
                    ));
                    String::new()
                };
                write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{reply}",
                    reply.len()
                )
                .unwrap();
            }
            got
        });
        let sent = send_files(
            &format!("http://127.0.0.1:{port}"),
            &[
                root.join("Trip").to_string_lossy().into_owned(),
                root.join("two.bin").to_string_lossy().into_owned(),
            ],
            None,
            &crate::fsops::Silent,
        );
        let got = receiver.join().unwrap();
        std::fs::remove_dir_all(root).unwrap();
        assert_eq!(sent, Ok(2));
        assert_eq!(
            got,
            vec![
                "prepare 2".to_string(),
                "upload /api/localsend/v2/upload?sessionid=s1&fileid=0&token=ta 5".to_string(),
                "upload /api/localsend/v2/upload?sessionid=s1&fileid=1&token=tb 100000".to_string(),
            ]
        );
    }

    #[test]
    fn refuses_unknown_targets_before_any_io() {
        assert!(send_files(
            "file:///etc",
            &["/etc/hosts".into()],
            None,
            &crate::fsops::Silent
        )
        .is_err());
    }

    /// Sends to a real LocalSend receiver at `LOCALSEND_URL` that has
    /// quick save on and PIN `LOCALSEND_PIN`: no PIN, a wrong one, the
    /// right one.
    #[test]
    #[ignore]
    fn live_send_with_pin() {
        let url = std::env::var("LOCALSEND_URL").expect("LOCALSEND_URL");
        let pin = std::env::var("LOCALSEND_PIN").expect("LOCALSEND_PIN");
        let dir = std::env::temp_dir().join("loaf-localsend-live");
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("hello.txt");
        std::fs::write(&file, b"hello from loaf").unwrap();
        let paths = vec![file.to_string_lossy().into_owned()];
        let silent = &crate::fsops::Silent;
        assert_eq!(
            send_files(&url, &paths, None, silent),
            Err(SendError::PinNeeded)
        );
        assert_eq!(
            send_files(&url, &paths, Some("nope"), silent),
            Err(SendError::PinWrong)
        );
        assert_eq!(send_files(&url, &paths, Some(&pin), silent), Ok(1));
    }
}
