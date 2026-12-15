//! LocalSend integration: find LocalSend devices on the local network and
//! send files to them over the LocalSend protocol (v2). Loaf only sends; it
//! announces itself while looking and never listens for incoming files.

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

/// A per-run fingerprint, so Loaf can tell its own announcement apart.
fn own_fingerprint() -> &'static str {
    static FP: std::sync::OnceLock<String> = std::sync::OnceLock::new();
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

/// Runs curl and splits its output into body and HTTP status.
fn curl(args: &[&str], stdin: Option<&[u8]>) -> Result<(String, u16), String> {
    let curl = util::which("curl").ok_or("curl is needed to send with LocalSend")?;
    let mut cmd = Command::new(curl);
    cmd.args(["-sk", "-w", "\n%{http_code}"]).args(args);
    let (_, out, err) = util::run_capture(cmd, stdin);
    let (body, code) = out.rsplit_once('\n').unwrap_or(("", out.as_str()));
    match code.trim().parse::<u16>() {
        Ok(0) | Err(_) => Err(if err.trim().is_empty() {
            "The device didn't answer".to_string()
        } else {
            err.trim().to_string()
        }),
        Ok(code) => Ok((body.to_string(), code)),
    }
}

/// Streams one file as a POST body. The file goes in through stdin, not
/// `-T <name>`, because curl reads `[` and `{` in that name as a pattern.
fn curl_upload(path: &Path, url: &str) -> Result<u16, String> {
    let curl = util::which("curl").ok_or("curl is needed to send with LocalSend")?;
    let file = std::fs::File::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let size = file.metadata().map(|m| m.len()).unwrap_or(0);
    let out = Command::new(curl)
        .args([
            "-sk",
            "--connect-timeout",
            "10",
            "-o",
            "/dev/null",
            "-w",
            "%{http_code}",
        ])
        .args(["-X", "POST", "-H", "Content-Type: application/octet-stream"])
        .arg(format!("-HContent-Length: {size}"))
        // `-T -` streams stdin; `--data-binary @-` would load it all first.
        .args(["-T", "-", url])
        .stdin(file)
        .stderr(std::process::Stdio::piped())
        .output()
        .map_err(|e| e.to_string())?;
    match String::from_utf8_lossy(&out.stdout).trim().parse::<u16>() {
        Ok(0) | Err(_) => {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            Err(if err.is_empty() {
                "The device stopped answering".into()
            } else {
                err
            })
        }
        Ok(code) => Ok(code),
    }
}

fn status_error(code: u16) -> String {
    match code {
        401 => "The device asks for a PIN, which Loaf can't send yet".into(),
        403 => "The device declined the files".into(),
        409 => "The device is busy with another transfer".into(),
        429 => "The device is getting too many requests; try again shortly".into(),
        _ => format!("The device answered with error {code}"),
    }
}

/// Sends files to a device found by `discover`. Waits while the person on
/// the other end accepts, then uploads each file in turn.
pub fn send_files(base_url: &str, paths: &[String]) -> Result<usize, String> {
    if !(base_url.starts_with("http://") || base_url.starts_with("https://")) {
        return Err("Unknown LocalSend device".into());
    }
    let files = collect_files(paths);
    if files.is_empty() {
        return Err("No files to share".into());
    }
    let body = prepare_body(&files).to_string();
    let url = format!("{base_url}{API}/prepare-upload");
    let (resp, code) = curl(
        &[
            "--max-time",
            "300",
            "-H",
            "Content-Type: application/json",
            "--data-binary",
            "@-",
            &url,
        ],
        Some(body.as_bytes()),
    )?;
    if code == 204 {
        return Ok(files.len());
    }
    if code != 200 {
        return Err(status_error(code));
    }
    let resp: serde_json::Value = serde_json::from_str(&resp).map_err(|e| e.to_string())?;
    let session = resp
        .get("sessionId")
        .and_then(|s| s.as_str())
        .ok_or("The device sent no session")?
        .to_string();
    let tokens = resp
        .get("files")
        .and_then(|f| f.as_object())
        .cloned()
        .unwrap_or_default();
    for (i, (path, _)) in files.iter().enumerate() {
        let id = i.to_string();
        // The receiver leaves out files it already has or doesn't want.
        let Some(token) = tokens.get(&id).and_then(|t| t.as_str()) else {
            continue;
        };
        let url = format!(
            "{base_url}{API}/upload?sessionId={}&fileId={id}&token={}",
            encode(&session),
            encode(token)
        );
        let code = curl_upload(path, &url)?;
        if code != 200 {
            let cancel = format!("{base_url}{API}/cancel?sessionId={}", encode(&session));
            let _ = curl(&["--max-time", "5", "-X", "POST", &cancel], None);
            return Err(status_error(code));
        }
    }
    Ok(files.len())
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
        let mut stream = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
        let body = r#"{"alias":"Desk","fingerprint":"zzz","port":53317,"protocol":"https","deviceType":"desktop"}"#;
        write!(
            stream,
            "POST /api/localsend/v2/register HTTP/1.1\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
        .unwrap();
        let mut reply = String::new();
        let _ = stream.read_to_string(&mut reply);
        assert!(reply.starts_with("HTTP/1.1 200"));
        assert!(reply.contains("Loaf on "));
        let found = finder.join().unwrap();
        assert!(found
            .iter()
            .any(|d| d.alias == "Desk" && d.base_url == "https://127.0.0.1:53317"));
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
        assert!(send_files("file:///etc", &["/etc/hosts".into()]).is_err());
    }
}
