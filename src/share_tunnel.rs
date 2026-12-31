//! One Cloudflare quick tunnel for every share. Cloudflare refuses new quick
//! tunnels after about twenty in a few minutes, and a new one takes 10 to 30
//! seconds to answer, so shares reuse a tunnel that still answers and only
//! start one when there is none or it stopped working.
//!
//! The tunnel points at a small gateway on loopback, which hands each request
//! to the share whose public code starts its path.

use crate::message::{Message, MessageKey};
use crate::util;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

/// Path the gateway answers itself, used to check that a tunnel still works.
const HEALTH_PATH: &str = "/_loaf/ok";
/// How many times a new tunnel is started when its link doesn't answer.
const TUNNEL_ATTEMPTS: usize = 2;
/// How long a new tunnel link gets to answer. Looked up over DNS-over-HTTPS
/// the link answers in 10 to 30 seconds.
const TUNNEL_READY_SECS: u64 = 90;
/// Resolver used to check tunnel links. A quick tunnel's hostname is not in
/// DNS for the first seconds, and the system resolver caches that "no such
/// host" answer for a minute, so asking it early breaks the link on this
/// computer for a minute or more after it starts working everywhere else.
const TUNNEL_DOH_URL: &str = "https://cloudflare-dns.com/dns-query";
/// Longest request head the gateway reads before giving up on a client.
const MAX_HEAD: usize = 16 * 1024;

struct Tunnel {
    child: Child,
    base: String,
    stop: Arc<AtomicBool>,
}

impl Tunnel {
    fn close(mut self) {
        self.stop.store(true, Ordering::SeqCst);
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct Gateway {
    port: u16,
    /// Lowercase public share code to the port of that share's server.
    routes: Mutex<HashMap<String, u16>>,
    /// Held while a tunnel is checked or started, so shares created at the
    /// same time wait for one tunnel instead of each starting their own.
    tunnel: Mutex<Option<Tunnel>>,
}

static GATEWAY: OnceLock<Result<Gateway, String>> = OnceLock::new();

fn gateway() -> Result<&'static Gateway, String> {
    GATEWAY
        .get_or_init(|| {
            let listener = TcpListener::bind("127.0.0.1:0").map_err(|e| {
                Message::key(MessageKey::ShareErrorBindPort)
                    .text(e.to_string())
                    .to_string()
            })?;
            let port = listener.local_addr().map_err(|e| e.to_string())?.port();
            thread::spawn(move || {
                for stream in listener.incoming().flatten() {
                    thread::spawn(move || {
                        if let Ok(gw) = gateway() {
                            relay(gw, stream);
                        }
                    });
                }
            });
            Ok(Gateway {
                port,
                routes: Mutex::new(HashMap::new()),
                tunnel: Mutex::new(None),
            })
        })
        .as_ref()
        .map_err(Clone::clone)
}

/// Sends tunnel requests for `code` to the share server on `port`.
pub fn add_route(code: &str, port: u16) -> Result<(), String> {
    gateway()?
        .routes
        .lock()
        .unwrap()
        .insert(code.to_ascii_lowercase(), port);
    Ok(())
}

pub fn remove_route(code: &str) {
    if let Ok(gw) = gateway() {
        gw.routes.lock().unwrap().remove(&code.to_ascii_lowercase());
    }
}

/// Public base URL of the shared tunnel. Reuses the running tunnel when it
/// still answers, otherwise starts a new one and waits until it answers.
pub fn acquire(bin: &Path, cancelled: &dyn Fn() -> bool) -> Result<String, String> {
    let gw = gateway()?;
    let mut slot = gw.tunnel.lock().unwrap();
    if let Some(cur) = slot.as_mut() {
        let running = matches!(cur.child.try_wait(), Ok(None));
        let health = format!("{}{}", cur.base, HEALTH_PATH);
        // A fresh tunnel can miss a request or two while Cloudflare spreads
        // it, and replacing it costs a new tunnel against the limit, so give
        // a running one a few tries.
        if running && still_answers(&health) {
            return Ok(cur.base.clone());
        }
    }
    if let Some(old) = slot.take() {
        old.close();
    }

    let mut error = Message::key(MessageKey::ShareErrorTimeout).to_string();
    for _ in 0..TUNNEL_ATTEMPTS {
        if cancelled() {
            break;
        }
        match start_tunnel(bin, gw.port) {
            Ok(t) => {
                if tunnel_answers(&format!("{}{}", t.base, HEALTH_PATH), cancelled) {
                    let base = t.base.clone();
                    *slot = Some(t);
                    return Ok(base);
                }
                t.close();
                error = Message::key(MessageKey::ShareErrorTimeout).to_string();
            }
            Err(e) => {
                // Starting another tunnel while Cloudflare refuses new ones
                // only keeps the limit going.
                let limited = e == Message::key(MessageKey::ShareErrorRateLimited).to_string();
                error = e;
                if limited {
                    break;
                }
            }
        }
    }
    Err(error)
}

/// Passes one request from the tunnel to the share it names and the answer
/// back. Every share response closes its connection, so one request per
/// connection is enough.
fn relay(gw: &Gateway, mut client: TcpStream) {
    let _ = client.set_read_timeout(Some(Duration::from_secs(15)));
    let mut head = Vec::new();
    let mut buf = [0u8; 4096];
    while !head.windows(4).any(|w| w == b"\r\n\r\n") {
        match client.read(&mut buf) {
            Ok(0) | Err(_) => return,
            Ok(n) => head.extend_from_slice(&buf[..n]),
        }
        if head.len() > MAX_HEAD {
            return;
        }
    }
    let line = head.split(|b| *b == b'\n').next().unwrap_or_default();
    let line = String::from_utf8_lossy(line);
    let path = line.split_whitespace().nth(1).unwrap_or("/");
    let path = path.split('?').next().unwrap_or("/");

    if path == HEALTH_PATH {
        let _ = client.write_all(
            b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\
              Cache-Control: no-store\r\nConnection: close\r\n\r\nok",
        );
        return;
    }

    let mut parts = path.trim_start_matches('/').split('/');
    let mut code = parts.next().unwrap_or("");
    if code == "download" {
        code = parts.next().unwrap_or("");
    }
    let port = gw
        .routes
        .lock()
        .unwrap()
        .get(&code.to_ascii_lowercase())
        .copied();
    let Some(port) = port else {
        let _ = client.write_all(
            b"HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 9\r\n\
              Connection: close\r\n\r\nNot Found",
        );
        return;
    };
    let Ok(mut upstream) = TcpStream::connect(("127.0.0.1", port)) else {
        let _ = client.write_all(
            b"HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain\r\nContent-Length: 14\r\n\
              Connection: close\r\n\r\nShare stopped.",
        );
        return;
    };
    if upstream.write_all(&head).is_err() {
        return;
    }
    let _ = client.set_read_timeout(None);
    if let (Ok(mut c_in), Ok(mut u_out)) = (client.try_clone(), upstream.try_clone()) {
        thread::spawn(move || {
            let _ = std::io::copy(&mut c_in, &mut u_out);
            let _ = u_out.shutdown(Shutdown::Write);
        });
    }
    let _ = std::io::copy(&mut upstream, &mut client);
    let _ = client.shutdown(Shutdown::Both);
}

/// HTTP status of one request to `url`, or an empty string when it failed.
fn http_status(curl: &Path, url: &str, doh: bool) -> String {
    let mut cmd = Command::new(curl);
    cmd.args(["-s", "-o", "/dev/null", "-w", "%{http_code}", "-m", "8"]);
    if doh {
        cmd.args(["--doh-url", TUNNEL_DOH_URL]);
    }
    cmd.arg(url)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default()
}

/// Whether DNS-over-HTTPS works on this network.
fn doh_works(curl: &Path) -> bool {
    http_status(curl, "https://www.cloudflare.com/cdn-cgi/trace", true) == "200"
}

/// Whether a link that was working still answers. Without curl it is
/// assumed to work.
fn still_answers(url: &str) -> bool {
    let Some(curl) = util::which("curl") else {
        return true;
    };
    let doh = doh_works(&curl);
    for attempt in 0..4 {
        if attempt > 0 {
            thread::sleep(Duration::from_secs(2));
        }
        if http_status(&curl, url, doh) == "200" {
            return true;
        }
    }
    false
}

/// True once a new tunnel link answers with 200. Without curl the link can't
/// be checked, so it is used as is.
fn tunnel_answers(url: &str, cancelled: &dyn Fn() -> bool) -> bool {
    let Some(curl) = util::which("curl") else {
        return true;
    };
    // Networks that block DNS-over-HTTPS fall back to the system resolver,
    // given a head start so its first lookup is less likely to miss.
    let doh = doh_works(&curl);
    let start = Instant::now();
    let deadline = start + Duration::from_secs(TUNNEL_READY_SECS);
    let first_plain_check = start + Duration::from_secs(20);
    loop {
        if cancelled() {
            return false;
        }
        if (doh || Instant::now() >= first_plain_check) && http_status(&curl, url, doh) == "200" {
            return true;
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_secs(2));
    }
}

/// Starts a Cloudflare quick tunnel to the local port and returns it once it
/// printed its public base URL.
fn start_tunnel(bin: &Path, local_port: u16) -> Result<Tunnel, String> {
    let mut cmd = Command::new(bin);
    cmd.args([
        "tunnel",
        "--url",
        &format!("http://127.0.0.1:{}", local_port),
        "--no-autoupdate",
    ])
    .stdin(Stdio::null())
    .stdout(Stdio::null())
    .stderr(Stdio::piped());
    // Ensure cloudflared exits if Loaf dies unexpectedly.
    unsafe {
        cmd.pre_exec(|| {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
            Ok(())
        });
    }
    let mut child = cmd.spawn().map_err(|e| {
        Message::key(MessageKey::ShareErrorSpawnCloudflared)
            .text(e.to_string())
            .to_string()
    })?;

    let stderr = child
        .stderr
        .take()
        .ok_or_else(|| Message::key(MessageKey::ShareErrorCaptureStderr).to_string())?;

    // cloudflared logs to stderr for as long as it runs; the reader keeps
    // draining it so the pipe never fills and blocks the tunnel.
    let (url_tx, url_rx) = std::sync::mpsc::channel();
    let stop = Arc::new(AtomicBool::new(false));
    let stop_for_reader = stop.clone();
    thread::spawn(move || {
        let reader = BufReader::new(stderr);
        let mut found = false;
        for line in reader.lines().map_while(Result::ok) {
            // Cloudflare limits how many quick tunnels one address may start;
            // past that it answers 429 for ten minutes or more.
            if !found && line.contains("status 429") {
                let _ = url_tx.send(Err(
                    Message::key(MessageKey::ShareErrorRateLimited).to_string()
                ));
                found = true;
            }
            if !found {
                if let Some(word) = line.split_whitespace().find(|w| {
                    (w.starts_with("https://") || w.starts_with("http://"))
                        && w.contains(".trycloudflare.com")
                }) {
                    let url = word.trim_end_matches(['|', ']']).to_string();
                    let _ = url_tx.send(Ok(url));
                    found = true;
                }
            }
            if stop_for_reader.load(Ordering::Relaxed) {
                break;
            }
        }
        if !found {
            let _ = url_tx.send(Err(Message::key(MessageKey::ShareErrorNoUrl).to_string()));
        }
    });

    let res = url_rx
        .recv_timeout(Duration::from_secs(30))
        .unwrap_or_else(|_| Err(Message::key(MessageKey::ShareErrorTimeout).to_string()));
    match res {
        Ok(base) => Ok(Tunnel { child, base, stop }),
        Err(e) => {
            stop.store(true, Ordering::SeqCst);
            let _ = child.kill();
            let _ = child.wait();
            Err(e)
        }
    }
}

#[cfg(test)]
pub(crate) fn kill_tunnel_for_test() {
    if let Ok(gw) = gateway() {
        if let Some(t) = gw.tunnel.lock().unwrap().as_mut() {
            let _ = t.child.kill();
            let _ = t.child.wait();
        }
    }
}
