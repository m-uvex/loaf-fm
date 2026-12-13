use crate::archive;
use crate::message::{Message, MessageKey};
use crate::netaddr;
use crate::share_relay;
use crate::share_server;
use crate::util;
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read};
use std::net::TcpListener;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ShareItem {
    pub id: String,
    pub name: String,
    pub original_path: String,
    pub file_path: String,
    pub is_archive: bool,
    pub size_bytes: u64,
    pub created_at: u64,
    pub expires_at: u64, // 0 if no expiration
    pub port: u16,
    pub url: String,
    pub status: String, // "starting", "ready", "error", "expired"
    pub error_message: Option<String>,
    pub bytes_sent: u64,
    pub download_count: u32,
    pub links: Vec<ShareLink>,
    #[serde(skip)]
    pub temp_file_to_delete: Option<PathBuf>,
}

/// One address a share can be opened at. Local shares get one per usable
/// network (LAN, Tailscale, ...); tunnel shares get the public URL.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct ShareLink {
    pub label: String,
    pub kind: String,
    pub url: String,
}

pub struct ShareManager {
    shares: Mutex<HashMap<String, ShareItem>>,
    handles: Mutex<HashMap<String, ActiveShareHandle>>,
    cloudflared_installing: AtomicBool,
}

struct ActiveShareHandle {
    stop_flag: Arc<AtomicBool>,
    bytes_sent: Arc<AtomicU64>,
    child_process: Option<Child>,
    temp_file: Option<PathBuf>,
    short_link: Option<share_relay::Registration>,
}

/// Ports tried first for local network shares.
pub const LAN_PORT_FIRST: u16 = 47800;
pub const LAN_PORT_LAST: u16 = 47819;

static MANAGER: OnceLock<ShareManager> = OnceLock::new();

pub fn get_manager() -> &'static ShareManager {
    MANAGER.get_or_init(|| ShareManager {
        shares: Mutex::new(HashMap::new()),
        handles: Mutex::new(HashMap::new()),
        cloudflared_installing: AtomicBool::new(false),
    })
}

/// Find cloudflared binary, checking system PATH, then ~/.local/share/loaf/bin/cloudflared
pub fn find_cloudflared() -> Option<PathBuf> {
    if let Some(p) = util::which("cloudflared") {
        return Some(p);
    }
    let local = util::data_home().join("loaf/bin/cloudflared");
    if local.is_file() {
        return Some(local);
    }
    None
}

pub fn is_cloudflared_installed() -> bool {
    find_cloudflared().is_some()
}

/// Downloads and installs cloudflared asynchronously if not already installed.
pub fn ensure_cloudflared_installed(on_complete: Box<dyn FnOnce(bool, String) + Send + 'static>) {
    if is_cloudflared_installed() {
        on_complete(true, String::new());
        return;
    }

    let mgr = get_manager();
    if mgr.cloudflared_installing.swap(true, Ordering::SeqCst) {
        on_complete(
            false,
            Message::key(MessageKey::ShareErrorInstallInProgress).to_string(),
        );
        return;
    }

    thread::spawn(move || {
        let res = install_cloudflared_sync();
        get_manager()
            .cloudflared_installing
            .store(false, Ordering::SeqCst);
        match res {
            Ok(path) => on_complete(true, path.to_string_lossy().to_string()),
            Err(e) => on_complete(false, e),
        }
    });
}

fn install_cloudflared_sync() -> Result<PathBuf, String> {
    let dest_dir = util::data_home().join("loaf/bin");
    std::fs::create_dir_all(&dest_dir).map_err(|e| {
        Message::key(MessageKey::ShareErrorCreateBinDir)
            .text(e.to_string())
            .to_string()
    })?;
    let dest_bin = dest_dir.join("cloudflared");
    let tmp_bin = dest_dir.join("cloudflared.tmp");

    let arch = match std::env::consts::ARCH {
        "x86_64" => "amd64",
        "aarch64" => "arm64",
        "arm" => "arm",
        other => {
            return Err(Message::key(MessageKey::ShareErrorUnsupportedArch)
                .text(other.to_string())
                .to_string())
        }
    };

    let url = format!(
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-{}",
        arch
    );

    // Download with whichever of curl, python3 or wget is installed.
    let downloaded = if let Some(curl) = util::which("curl") {
        let status = Command::new(curl)
            .args(["-fsSL", "-o", tmp_bin.to_str().unwrap(), &url])
            .status();
        matches!(status, Ok(s) if s.success())
    } else if let Some(wget) = util::which("wget") {
        let status = Command::new(wget)
            .args(["-q", "-O", tmp_bin.to_str().unwrap(), &url])
            .status();
        matches!(status, Ok(s) if s.success())
    } else if let Some(py) = util::which("python3") {
        let py_script = format!(
            "import urllib.request\nreq = urllib.request.Request('{}', headers={{'User-Agent': 'loaf/0.2'}})\nwith urllib.request.urlopen(req) as r, open('{}', 'wb') as f:\n    f.write(r.read())",
            url, tmp_bin.to_str().unwrap()
        );
        let status = Command::new(py).args(["-c", &py_script]).status();
        matches!(status, Ok(s) if s.success())
    } else {
        return Err(Message::key(MessageKey::ShareErrorToolMissing).to_string());
    };

    if !downloaded || !tmp_bin.exists() {
        let _ = std::fs::remove_file(&tmp_bin);
        return Err(Message::key(MessageKey::ShareErrorDownloadFailed).to_string());
    }

    if let Ok(meta) = std::fs::metadata(&tmp_bin) {
        let mut perms = meta.permissions();
        perms.set_mode(0o755);
        let _ = std::fs::set_permissions(&tmp_bin, perms);
    }

    std::fs::rename(&tmp_bin, &dest_bin).map_err(|e| {
        Message::key(MessageKey::ShareErrorMoveBinary)
            .text(e.to_string())
            .to_string()
    })?;
    Ok(dest_bin)
}

impl ShareManager {
    pub fn list_shares_json(&self) -> String {
        let mut shares: Vec<ShareItem> = {
            let guard = self.shares.lock().unwrap();
            guard.values().cloned().collect()
        };

        {
            let handles = self.handles.lock().unwrap();
            for s in &mut shares {
                if let Some(h) = handles.get(&s.id) {
                    s.bytes_sent = h.bytes_sent.load(Ordering::Relaxed);
                }
            }
        }

        // Sort newest first
        shares.sort_by_key(|share| std::cmp::Reverse(share.created_at));
        serde_json::to_string(&shares).unwrap_or_else(|_| "[]".into())
    }

    /// Why a share has no internet link, or an empty string when there is no reason to show.
    pub fn error_of(&self, share_id: &str) -> String {
        self.shares
            .lock()
            .unwrap()
            .get(share_id)
            .and_then(|s| s.error_message.clone())
            .unwrap_or_default()
    }

    pub fn links_of(&self, share_id: &str) -> Vec<ShareLink> {
        self.shares
            .lock()
            .unwrap()
            .get(share_id)
            .map(|s| s.links.clone())
            .unwrap_or_default()
    }

    pub fn stop_share(&self, share_id: &str) -> bool {
        let mut h_guard = self.handles.lock().unwrap();
        if let Some(mut handle) = h_guard.remove(share_id) {
            handle.stop_flag.store(true, Ordering::SeqCst);
            if let Some(mut child) = handle.child_process.take() {
                let _ = child.kill();
            }
            if let Some(tmp) = handle.temp_file.take() {
                let _ = std::fs::remove_file(tmp);
            }
            if let Some(link) = handle.short_link.take() {
                link.delete();
            }
        }

        let mut s_guard = self.shares.lock().unwrap();
        if let Some(s) = s_guard.get_mut(share_id) {
            s.status = "expired".into();
            return true;
        }
        false
    }

    pub fn remove_share(&self, share_id: &str) -> bool {
        self.stop_share(share_id);
        let mut s_guard = self.shares.lock().unwrap();
        s_guard.remove(share_id).is_some()
    }
}

pub struct CreateShareParams {
    pub paths: Vec<PathBuf>,
    pub compress_folders: bool,
    pub compress_files: bool,
    pub format: String,
    pub password: String,
    pub expiration_hours: u32, // 0 for none
    pub throttle_kbps: u32,    // 0 for unlimited
}

/// Spawns the sharing pipeline in background thread.
/// Calls on_url(Result<(share_id, url), error>) when ready or on error.
pub fn start_share_pipeline<F>(params: CreateShareParams, on_url: F)
where
    F: FnOnce(Result<(String, String), String>) + Send + 'static,
{
    thread::spawn(move || {
        let res = run_share_pipeline(params);
        match res {
            Ok((id, url)) => on_url(Ok((id, url))),
            Err(e) => on_url(Err(e)),
        }
    });
}

fn run_share_pipeline(params: CreateShareParams) -> Result<(String, String), String> {
    if params.paths.is_empty() {
        return Err(Message::key(MessageKey::ShareErrorNoFiles).to_string());
    }

    let cloudflared_bin = find_cloudflared();

    let single = params.paths.len() == 1;
    let single_path = &params.paths[0];
    let is_dir = single_path.is_dir();

    let needs_archive = if !single {
        params.compress_folders && params.paths.iter().any(|p| p.is_dir())
            || params.compress_files && params.paths.iter().all(|p| p.is_file())
    } else if is_dir {
        params.compress_folders
    } else {
        params.compress_files
    };

    let (file_to_serve, serve_name, temp_file) = if needs_archive {
        let base = if single {
            if is_dir {
                single_path
                    .file_name()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .to_string()
            } else {
                single_path
                    .file_stem()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .to_string()
            }
        } else {
            "Shared_Files".to_string()
        };

        let ext = match params.format.as_str() {
            "7z" => "7z",
            "tar.gz" => "tar.gz",
            _ => "zip",
        };

        let temp_dir = std::env::temp_dir().join(format!("loaf-share-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&temp_dir);
        let archive_target = temp_dir.join(format!("{}.{}", base, ext));

        archive::compress(
            &archive_target,
            &params.paths,
            &params.format,
            &params.password,
            &|| false,
        )
        .map_err(|e| {
            Message::key(MessageKey::ShareErrorCompressionFailed)
                .text(e.to_string())
                .to_string()
        })?;

        let name = format!("{}.{}", base, ext);
        (archive_target.clone(), name, Some(archive_target))
    } else {
        let name = if single {
            single_path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .to_string()
        } else {
            format!("{} items", params.paths.len())
        };
        (single_path.clone(), name, None)
    };

    let roots: Vec<(String, PathBuf)> = if needs_archive {
        vec![(serve_name.clone(), file_to_serve.clone())]
    } else {
        let mut seen: HashMap<String, u32> = HashMap::new();
        params
            .paths
            .iter()
            .map(|p| {
                let base = p
                    .file_name()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .to_string();
                let n = seen.entry(base.clone()).or_insert(0);
                *n += 1;
                let name = if *n == 1 {
                    base
                } else {
                    format!("{} ({})", base, n)
                };
                (name, p.clone())
            })
            .collect()
    };
    let file_size: u64 = roots.iter().map(|(_, p)| tree_size(p)).sum();

    // Listen on every interface so devices on the network or a VPN can
    // reach the share directly; a fixed port range lets one firewall rule
    // cover it. The tunnel connects through loopback.
    let listener = (LAN_PORT_FIRST..=LAN_PORT_LAST)
        .find_map(|p| TcpListener::bind(("0.0.0.0", p)).ok())
        .map(Ok)
        .unwrap_or_else(|| TcpListener::bind("0.0.0.0:0"));
    let listener = listener.map_err(|e| {
        Message::key(MessageKey::ShareErrorBindPort)
            .text(e.to_string())
            .to_string()
    })?;
    let local_port = listener.local_addr().map_err(|e| e.to_string())?.port();

    let share_id = format!(
        "{:x}",
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis()
    );
    let token = random_code(SHORT_CODE_LEN);
    let public_token = random_code(PUBLIC_CODE_LEN);

    let now_sec = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let expires_at = if params.expiration_hours > 0 {
        now_sec + (params.expiration_hours as u64) * 3600
    } else {
        0
    };

    let stop_flag = Arc::new(AtomicBool::new(false));
    let bytes_sent = Arc::new(AtomicU64::new(0));

    let item = ShareItem {
        id: share_id.clone(),
        name: serve_name.clone(),
        original_path: single_path.to_string_lossy().to_string(),
        file_path: file_to_serve.to_string_lossy().to_string(),
        is_archive: needs_archive,
        size_bytes: file_size,
        created_at: now_sec,
        expires_at,
        port: local_port,
        url: String::new(),
        status: "starting".into(),
        error_message: None,
        bytes_sent: 0,
        download_count: 0,
        links: Vec::new(),
        temp_file_to_delete: temp_file.clone(),
    };

    {
        let mut guard = get_manager().shares.lock().unwrap();
        guard.insert(share_id.clone(), item);
    }

    let counter_id = share_id.clone();
    let ctx = Arc::new(share_server::ServerContext::new(
        share_server::ServedTree {
            title: serve_name.clone(),
            flatten_single_dir: !needs_archive && single && is_dir,
            roots,
            is_archive: needs_archive,
            password: params.password.clone(),
            expires_at,
            total_size: file_size,
            archive_format: params.format.clone(),
        },
        token.clone(),
        public_token.clone(),
        params.throttle_kbps,
        bytes_sent.clone(),
        Box::new(move || {
            let mut s_guard = get_manager().shares.lock().unwrap();
            if let Some(s) = s_guard.get_mut(&counter_id) {
                s.download_count += 1;
            }
        }),
    ));
    let srv_stop = stop_flag.clone();
    thread::spawn(move || share_server::run(listener, ctx, srv_stop));

    // Public tunnel link first, then every direct address. A tunnel failure
    // still leaves the direct links working.
    let mut links: Vec<ShareLink> = Vec::new();
    let mut child = None;
    let mut tunnel_error = None;
    let mut short_link = None;
    match cloudflared_bin {
        Some(bin) => {
            // A quick tunnel prints its URL before the edge serves it, so a link
            // handed out at once can open on a Cloudflare error page. Only use a
            // tunnel once its public link answers; otherwise start it again.
            for _ in 0..TUNNEL_ATTEMPTS {
                match start_tunnel(&bin, local_port, &stop_flag) {
                    Ok((mut c, base)) => {
                        let tunnel_url = format!("{}/{}/", base, public_token);
                        if tunnel_answers(&tunnel_url, &|| share_cancelled(&share_id)) {
                            child = Some(c);
                            short_link = share_relay::register(&tunnel_url, expires_at);
                            if let Some(link) = &short_link {
                                link.keep_alive(expires_at, stop_flag.clone());
                            }
                            links.push(ShareLink {
                                label: "Internet".into(),
                                kind: "internet".into(),
                                url: short_link.as_ref().map_or(tunnel_url, |l| l.url.clone()),
                            });
                            tunnel_error = None;
                            break;
                        }
                        let _ = c.kill();
                        let _ = c.wait();
                        tunnel_error =
                            Some(Message::key(MessageKey::ShareErrorTimeout).to_string());
                    }
                    Err(e) => tunnel_error = Some(e),
                }
                if stop_flag.load(Ordering::Relaxed) || share_cancelled(&share_id) {
                    break;
                }
            }
        }
        None => {
            tunnel_error = Some(Message::key(MessageKey::ShareErrorCloudflaredMissing).to_string())
        }
    }
    links.extend(netaddr::usable_addresses().into_iter().map(|a| ShareLink {
        url: format!("http://{}:{}/{}/", a.ip, local_port, token),
        label: a.label,
        kind: a.kind,
    }));
    if share_cancelled(&share_id) || links.is_empty() {
        // Nothing else holds the server or tunnel yet, so stop them here.
        stop_flag.store(true, Ordering::SeqCst);
        if let Some(mut c) = child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
        if let Some(tmp) = temp_file.as_ref() {
            let _ = std::fs::remove_file(tmp);
        }
        get_manager().stop_share(&share_id);
        if links.is_empty() {
            return Err(tunnel_error
                .unwrap_or_else(|| Message::key(MessageKey::ShareErrorNoNetwork).to_string()));
        }
        return Err(Message::raw("cancelled").to_string());
    }
    if child.is_none() {
        // Direct links still work, so the share stays up. Record why the
        // internet link is missing.
        if let Some(s) = get_manager().shares.lock().unwrap().get_mut(&share_id) {
            s.error_message = tunnel_error.clone();
        }
    }
    let direct_url = links[0].url.clone();

    {
        let mut h_guard = get_manager().handles.lock().unwrap();
        h_guard.insert(
            share_id.clone(),
            ActiveShareHandle {
                stop_flag: stop_flag.clone(),
                bytes_sent: bytes_sent.clone(),
                child_process: child,
                temp_file,
                short_link,
            },
        );
    }

    {
        let mut s_guard = get_manager().shares.lock().unwrap();
        if let Some(s) = s_guard.get_mut(&share_id) {
            s.url = direct_url.clone();
            s.links = links.clone();
            s.status = "ready".into();
        }
    }

    // Close the share once it expires.
    if params.expiration_hours > 0 {
        let exp_id = share_id.clone();
        let exp_hours = params.expiration_hours;
        thread::spawn(move || {
            thread::sleep(Duration::from_secs((exp_hours as u64) * 3600));
            get_manager().stop_share(&exp_id);
        });
    }

    Ok((share_id, direct_url))
}

/// How many times the tunnel is started again when its link doesn't answer.
const TUNNEL_ATTEMPTS: usize = 2;
/// How long a new tunnel link gets to answer. Quick tunnels measured at 40 to
/// 76 seconds before the edge serves them, so a shorter wait threw away
/// tunnels that were about to work.
const TUNNEL_READY_SECS: u64 = 120;

/// True once the share was stopped while it was starting.
fn share_cancelled(share_id: &str) -> bool {
    match get_manager().shares.lock().unwrap().get(share_id) {
        Some(s) => s.status == "expired",
        None => true,
    }
}

/// True once the public link answers with 200. Without curl the link can't be
/// checked, so it is used as before.
fn tunnel_answers(url: &str, cancelled: &dyn Fn() -> bool) -> bool {
    let Some(curl) = util::which("curl") else {
        return true;
    };
    let deadline = std::time::Instant::now() + Duration::from_secs(TUNNEL_READY_SECS);
    loop {
        if cancelled() {
            return false;
        }
        let code = Command::new(&curl)
            .args([
                "-s",
                "-o",
                "/dev/null",
                "-w",
                "%{http_code}",
                "-m",
                "8",
                url,
            ])
            .output()
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
            .unwrap_or_default();
        if code == "200" {
            return true;
        }
        if std::time::Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_secs(2));
    }
}

/// Starts a Cloudflare quick tunnel to the local port and returns the process
/// with the public base URL it printed.
fn start_tunnel(
    bin: &std::path::Path,
    local_port: u16,
    stop_flag: &Arc<AtomicBool>,
) -> Result<(Child, String), String> {
    let mut cloudflared_cmd = Command::new(bin);
    cloudflared_cmd
        .args([
            "tunnel",
            "--url",
            &format!("http://127.0.0.1:{}", local_port),
            "--no-autoupdate",
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    let mut child = cloudflared_cmd.spawn().map_err(|e| {
        Message::key(MessageKey::ShareErrorSpawnCloudflared)
            .text(e.to_string())
            .to_string()
    })?;

    let stderr = child
        .stderr
        .take()
        .ok_or_else(|| Message::key(MessageKey::ShareErrorCaptureStderr).to_string())?;

    // Read stderr until we find https://*.trycloudflare.com
    let (url_tx, url_rx) = std::sync::mpsc::channel();
    let stop_for_reader = stop_flag.clone();

    thread::spawn(move || {
        let reader = BufReader::new(stderr);
        let mut found = false;
        for line in reader.lines().map_while(Result::ok) {
            if !found {
                for word in line.split_whitespace() {
                    if (word.starts_with("https://") && word.contains(".trycloudflare.com"))
                        || (word.starts_with("http://") && word.contains(".trycloudflare.com"))
                    {
                        let mut clean_url = word.trim().to_string();
                        if clean_url.ends_with('|') || clean_url.ends_with(']') {
                            clean_url.pop();
                        }
                        let _ = url_tx.send(Ok(clean_url));
                        found = true;
                        break;
                    }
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

    match url_rx.recv_timeout(Duration::from_secs(30)) {
        Ok(Ok(u)) => Ok((child, u)),
        Ok(Err(e)) => {
            let _ = child.kill();
            Err(e)
        }
        Err(_) => {
            let _ = child.kill();
            Err(Message::key(MessageKey::ShareErrorTimeout).to_string())
        }
    }
}

/// Characters for share codes: lowercase letters and digits without the
/// look-alikes 0/o, 1/l/i, so codes are easy to read out and type.
const CODE_ALPHABET: &[u8] = b"abcdefghjkmnpqrstuvwxyz23456789";
/// Direct network links: short enough to type, about 887 million codes, and
/// only reachable from the same network or VPN.
const SHORT_CODE_LEN: usize = 6;
/// Public tunnel links: about 79 bits, out of reach of guessing.
const PUBLIC_CODE_LEN: usize = 16;

/// Random share code from the kernel RNG, falling back to clock and pid noise.
fn random_code(len: usize) -> String {
    let mut buf = [0u8; 96];
    let ok = File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut buf))
        .is_ok();
    if !ok {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let seed = (now ^ ((std::process::id() as u128) << 64)).to_le_bytes();
        for chunk in buf.chunks_mut(16) {
            chunk.copy_from_slice(&seed[..chunk.len()]);
        }
    }
    // Rejection sampling keeps every character equally likely.
    let n = CODE_ALPHABET.len() as u8;
    let limit = 256 - (256 % n as u16);
    buf.iter()
        .filter(|b| (**b as u16) < limit)
        .map(|b| CODE_ALPHABET[(b % n) as usize] as char)
        .chain(std::iter::repeat('x'))
        .take(len)
        .collect()
}

fn tree_size(path: &std::path::Path) -> u64 {
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return 0;
    };
    if meta.is_dir() {
        std::fs::read_dir(path)
            .map(|rd| rd.flatten().map(|e| tree_size(&e.path())).sum())
            .unwrap_or(0)
    } else {
        meta.len()
    }
}


