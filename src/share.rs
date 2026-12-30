use crate::archive;
use crate::message::{Message, MessageKey};
use crate::netaddr;
use crate::share_relay;
use crate::share_server;
use crate::share_tunnel;
use crate::util;
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::net::TcpListener;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;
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
    /// Long code the internet link uses.
    #[serde(skip)]
    pub public_code: String,
    /// True while the internet link is still being set up.
    #[serde(skip)]
    pub tunnel_pending: bool,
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
    tunnel_base: Mutex<String>,
}

struct ActiveShareHandle {
    stop_flag: Arc<AtomicBool>,
    bytes_sent: Arc<AtomicU64>,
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
        tunnel_base: Mutex::new(String::new()),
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
            if let Some(tmp) = handle.temp_file.take() {
                let _ = std::fs::remove_file(tmp);
            }
            if let Some(link) = handle.short_link.take() {
                link.delete();
            }
        }

        let stopped = {
            let mut s_guard = self.shares.lock().unwrap();
            s_guard.get_mut(share_id).map(|s| {
                s.status = "expired".into();
                share_tunnel::remove_route(&s.public_code);
            })
        };
        crate::native::ffi::share_tray_changed();
        stopped.is_some()
    }

    pub fn stop_all(&self) {
        let ids: Vec<String> = self.shares.lock().unwrap().keys().cloned().collect();
        for id in ids {
            self.stop_share(&id);
        }
    }

    /// Running shares for the tray menu, newest first, with every reachable
    /// link and the state of the internet link ("ready", "loading", "error").
    pub fn tray_links_json(&self) -> String {
        let mut shares: Vec<ShareItem> = self
            .shares
            .lock()
            .unwrap()
            .values()
            .filter(|s| s.status == "ready" || s.status == "starting")
            .cloned()
            .collect();
        shares.sort_by_key(|s| std::cmp::Reverse(s.created_at));
        let list: Vec<serde_json::Value> = shares
            .iter()
            .map(|s| {
                let internet_ready = s.links.iter().any(|l| l.kind == "internet");
                let internet_state = if internet_ready {
                    "ready"
                } else if s.error_message.is_some() {
                    "error"
                } else {
                    "loading"
                };
                let links: Vec<serde_json::Value> = s
                    .links
                    .iter()
                    .map(|l| {
                        serde_json::json!({
                            "kind": l.kind,
                            "label": l.label,
                            "url": l.url,
                        })
                    })
                    .collect();
                serde_json::json!({
                    "id": s.id,
                    "name": s.name,
                    "expires_at": s.expires_at,
                    "starting": s.status == "starting",
                    "internet_state": internet_state,
                    "links": links,
                })
            })
            .collect();
        serde_json::Value::Array(list).to_string()
    }

    /// Adds or replaces a share's internet link once its tunnel is ready.
    /// Returns false when the share was stopped in the meantime.
    fn set_internet_link(&self, share_id: &str, url: &str) -> bool {
        let mut shares = self.shares.lock().unwrap();
        let Some(s) = shares.get_mut(share_id) else {
            return false;
        };
        if s.status == "expired" {
            return false;
        }
        s.tunnel_pending = false;
        s.error_message = None;
        s.status = "ready".into();
        s.url = url.to_string();
        let link = ShareLink {
            label: "Internet".into(),
            kind: "internet".into(),
            url: url.to_string(),
        };
        match s.links.iter_mut().find(|l| l.kind == "internet") {
            Some(l) => *l = link,
            None => s.links.insert(0, link),
        }
        true
    }

    /// Records why a share has no internet link; local links keep working.
    fn fail_internet(&self, share_id: &str, message: &str) {
        if let Some(s) = self.shares.lock().unwrap().get_mut(share_id) {
            if s.status != "expired" {
                s.tunnel_pending = false;
                s.error_message = Some(message.to_string());
            }
        }
    }

    /// Points every running share's internet link at the tunnel `base`, so
    /// shares made before the tunnel was replaced keep a working link.
    fn set_tunnel_base(&self, base: &str) {
        {
            let mut current = self.tunnel_base.lock().unwrap();
            if *current == base {
                return;
            }
            *current = base.to_string();
        }
        let handles = self.handles.lock().unwrap();
        for s in self.shares.lock().unwrap().values_mut() {
            if s.status != "ready" || s.public_code.is_empty() || s.tunnel_pending {
                continue;
            }
            let tunnel_url = format!("{}/{}/", base, s.public_code);
            let url = match handles.get(&s.id).and_then(|h| h.short_link.as_ref()) {
                Some(link) => {
                    link.retarget(&tunnel_url, s.expires_at);
                    link.url.clone()
                }
                None => tunnel_url,
            };
            s.url = url.clone();
            let link = ShareLink {
                label: "Internet".into(),
                kind: "internet".into(),
                url,
            };
            match s.links.iter_mut().find(|l| l.kind == "internet") {
                Some(l) => *l = link,
                None => s.links.insert(0, link),
            }
            s.error_message = None;
        }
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

/// Progress reported by the share pipeline. A share with local links is
/// opened right away, then changed again once the internet link resolves.
pub enum ShareEvent {
    Ready { share_id: String, url: String },
    Changed { share_id: String },
    Error { message: String },
}

/// Spawns the sharing pipeline in background thread and reports its progress.
pub fn start_share_pipeline<F>(params: CreateShareParams, on_event: F)
where
    F: Fn(ShareEvent) + Send + 'static,
{
    thread::spawn(move || {
        let opened = Arc::new(AtomicBool::new(false));
        let res = run_share_pipeline(params, &|event| {
            if matches!(event, ShareEvent::Ready { .. }) {
                opened.store(true, Ordering::SeqCst);
            }
            on_event(event);
        });
        if let Err(e) = res {
            if !opened.load(Ordering::SeqCst) && e != Message::raw("cancelled").to_string() {
                on_event(ShareEvent::Error { message: e });
            }
        }
    });
}

fn run_share_pipeline(
    params: CreateShareParams,
    on_event: &dyn Fn(ShareEvent),
) -> Result<(String, String), String> {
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

    let local_links: Vec<ShareLink> = netaddr::usable_addresses()
        .into_iter()
        .map(|a| ShareLink {
            url: format!("http://{}:{}/{}/", a.ip, local_port, token),
            label: a.label,
            kind: a.kind,
        })
        .collect();
    let first_local_url = local_links
        .first()
        .map(|l| l.url.clone())
        .unwrap_or_default();
    let opened_early = !local_links.is_empty();
    let tunnel_pending = cloudflared_bin.is_some();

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
        url: first_local_url.clone(),
        status: if opened_early {
            "ready".into()
        } else {
            "starting".into()
        },
        error_message: None,
        bytes_sent: 0,
        download_count: 0,
        links: local_links.clone(),
        temp_file_to_delete: temp_file.clone(),
        public_code: public_token.clone(),
        tunnel_pending,
    };

    {
        let mut guard = get_manager().shares.lock().unwrap();
        guard.insert(share_id.clone(), item);
    }
    {
        let mut h_guard = get_manager().handles.lock().unwrap();
        h_guard.insert(
            share_id.clone(),
            ActiveShareHandle {
                stop_flag: stop_flag.clone(),
                bytes_sent: bytes_sent.clone(),
                temp_file: temp_file.clone(),
                short_link: None,
            },
        );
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

    // Close the share once it expires.
    if params.expiration_hours > 0 {
        let exp_id = share_id.clone();
        let exp_hours = params.expiration_hours;
        thread::spawn(move || {
            thread::sleep(Duration::from_secs((exp_hours as u64) * 3600));
            get_manager().stop_share(&exp_id);
        });
    }

    // A share that is still starting also keeps Loaf running.
    crate::native::ffi::share_tray_changed();
    if opened_early {
        on_event(ShareEvent::Ready {
            share_id: share_id.clone(),
            url: first_local_url.clone(),
        });
    }

    // The direct links already work, so the tunnel is set up alongside them.
    // A tunnel failure still leaves those links working.
    let mut tunnel_error = None;
    let mut internet_url = None;
    match cloudflared_bin {
        Some(bin) => {
            let acquired = share_tunnel::add_route(&public_token, local_port)
                .and_then(|_| share_tunnel::acquire(&bin, &|| share_cancelled(&share_id)));
            match acquired {
                Ok(base) => {
                    if !share_cancelled(&share_id) {
                        let tunnel_url = format!("{}/{}/", base, public_token);
                        let short_link = share_relay::register(&tunnel_url, expires_at);
                        if let Some(link) = &short_link {
                            link.keep_alive(expires_at, stop_flag.clone());
                        }
                        let link_url = short_link.as_ref().map_or(tunnel_url, |l| l.url.clone());
                        let mut leftover = None;
                        let mut installed = false;
                        {
                            let mut h_guard = get_manager().handles.lock().unwrap();
                            match h_guard.get_mut(&share_id) {
                                Some(handle) => {
                                    handle.short_link = short_link;
                                    installed = true;
                                }
                                None => leftover = short_link,
                            }
                        }
                        if let Some(link) = leftover {
                            link.delete();
                        }
                        if installed && get_manager().set_internet_link(&share_id, &link_url) {
                            internet_url = Some(link_url);
                        }
                    }
                    get_manager().set_tunnel_base(&base);
                }
                Err(e) => tunnel_error = Some(e),
            }
        }
        None => {
            tunnel_error = Some(Message::key(MessageKey::ShareErrorCloudflaredMissing).to_string())
        }
    }

    let cancelled = share_cancelled(&share_id);
    if cancelled || (!opened_early && internet_url.is_none()) {
        // Nothing else holds the server or tunnel yet, so stop them here.
        stop_flag.store(true, Ordering::SeqCst);
        if let Some(tmp) = temp_file.as_ref() {
            let _ = std::fs::remove_file(tmp);
        }
        get_manager().stop_share(&share_id);
        if cancelled {
            return Err(Message::raw("cancelled").to_string());
        }
        return Err(tunnel_error
            .unwrap_or_else(|| Message::key(MessageKey::ShareErrorNoNetwork).to_string()));
    }
    if internet_url.is_none() {
        if let Some(err) = tunnel_error.as_deref() {
            get_manager().fail_internet(&share_id, err);
        }
    }
    crate::native::ffi::share_tray_changed();
    let ready_url = internet_url.unwrap_or(first_local_url);
    if opened_early {
        on_event(ShareEvent::Changed {
            share_id: share_id.clone(),
        });
    } else {
        on_event(ShareEvent::Ready {
            share_id: share_id.clone(),
            url: ready_url.clone(),
        });
    }
    Ok((share_id, ready_url))
}

/// True once the share was stopped while it was starting.
fn share_cancelled(share_id: &str) -> bool {
    match get_manager().shares.lock().unwrap().get(share_id) {
        Some(s) => s.status == "expired",
        None => true,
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

#[cfg(test)]
mod tray_tests {
    use super::*;

    fn test_share(
        id: &str,
        status: &str,
        links: Vec<ShareLink>,
        error: Option<&str>,
        created_at: u64,
    ) -> ShareItem {
        ShareItem {
            id: id.into(),
            name: format!("{id}.txt"),
            original_path: String::new(),
            file_path: String::new(),
            is_archive: false,
            size_bytes: 0,
            created_at,
            expires_at: 0,
            port: 0,
            url: String::new(),
            status: status.into(),
            error_message: error.map(str::to_string),
            bytes_sent: 0,
            download_count: 0,
            links,
            temp_file_to_delete: None,
            public_code: String::new(),
            tunnel_pending: false,
        }
    }

    fn link(kind: &str, label: &str, url: &str) -> ShareLink {
        ShareLink {
            label: label.into(),
            kind: kind.into(),
            url: url.into(),
        }
    }

    #[test]
    fn tray_links_carries_every_link_and_internet_state() {
        let mgr = get_manager();
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let ready = format!("tray-ready-{stamp}");
        let loading = format!("tray-loading-{stamp}");
        let error = format!("tray-error-{stamp}");
        {
            let mut guard = mgr.shares.lock().unwrap();
            guard.insert(
                ready.clone(),
                test_share(
                    &ready,
                    "ready",
                    vec![
                        link("internet", "Internet", "https://short.example/abc"),
                        link("lan", "Local network", "http://192.168.1.2:47800/abc/"),
                        link("tailscale", "Tailscale", "http://100.64.0.2:47800/abc/"),
                    ],
                    None,
                    30,
                ),
            );
            guard.insert(
                loading.clone(),
                test_share(
                    &loading,
                    "ready",
                    vec![link("lan", "Local network", "http://192.168.1.2:47801/def/")],
                    None,
                    20,
                ),
            );
            guard.insert(
                error.clone(),
                test_share(
                    &error,
                    "starting",
                    vec![],
                    Some("cloudflared missing"),
                    10,
                ),
            );
        }

        let parsed: serde_json::Value =
            serde_json::from_str(&mgr.tray_links_json()).expect("tray json parses");
        let shares = parsed.as_array().expect("tray json is an array");
        let ids: Vec<&str> = shares
            .iter()
            .map(|s| s["id"].as_str().unwrap())
            .collect();
        assert_eq!(ids, vec![ready.as_str(), loading.as_str(), error.as_str()]);

        let ready_json = &shares[0];
        assert_eq!(ready_json["internet_state"], "ready");
        assert_eq!(ready_json["starting"], false);
        assert_eq!(ready_json["links"].as_array().unwrap().len(), 3);
        assert_eq!(ready_json["links"][1]["kind"], "lan");
        assert_eq!(ready_json["links"][1]["label"], "Local network");
        assert_eq!(
            ready_json["links"][2]["url"],
            "http://100.64.0.2:47800/abc/"
        );

        let loading_json = &shares[1];
        assert_eq!(loading_json["internet_state"], "loading");
        assert_eq!(loading_json["links"].as_array().unwrap().len(), 1);

        let error_json = &shares[2];
        assert_eq!(error_json["internet_state"], "error");
        assert_eq!(error_json["starting"], true);
        assert_eq!(error_json["links"].as_array().unwrap().len(), 0);

        let mut guard = mgr.shares.lock().unwrap();
        guard.remove(&ready);
        guard.remove(&loading);
        guard.remove(&error);
    }
}

#[cfg(test)]
mod live_tests {
    use super::*;
    use std::time::Instant;

    fn fetch(args: &[&str]) -> (String, Vec<u8>) {
        let out = Command::new("curl")
            .args(["-s", "-m", "30", "-w", "\n%{http_code}"])
            .args(args)
            .output()
            .expect("curl");
        let mut body = out.stdout;
        let pos = body.iter().rposition(|b| *b == b'\n').unwrap_or(0);
        let code = String::from_utf8_lossy(&body[pos + 1..]).to_string();
        body.truncate(pos);
        (code, body)
    }

    fn make_file(dir: &std::path::Path, name: &str, len: usize) -> (PathBuf, Vec<u8>) {
        let data: Vec<u8> = (0..len).map(|i| (i * 31 % 251) as u8).collect();
        let p = dir.join(name);
        std::fs::write(&p, &data).unwrap();
        (p, data)
    }

    /// Opens one share the way a visitor does, through every link it lists.
    fn try_share(id: &str, file_name: &str, data: &[u8]) -> Vec<String> {
        let mut fails = Vec::new();
        let links = get_manager().links_of(id);
        if !links.iter().any(|l| l.kind == "internet") {
            fails.push(format!("no internet link: {}", get_manager().error_of(id)));
        }
        for l in &links {
            let (c, _) = fetch(&[&l.url]);
            if c != "200" {
                fails.push(format!("{} page -> {}", l.kind, c));
                continue;
            }
            let (c, body) = fetch(&[&format!("{}api/list", l.url)]);
            if c != "200" || !String::from_utf8_lossy(&body).contains(file_name) {
                fails.push(format!("{} list -> {}", l.kind, c));
            }
            let (c, body) = fetch(&[&format!("{}dl/{}", l.url, file_name)]);
            if c != "200" || body != data {
                fails.push(format!(
                    "{} download -> {} ({} of {} bytes)",
                    l.kind,
                    c,
                    body.len(),
                    data.len()
                ));
            }
            let (c, body) = fetch(&["-r", "100-199", &format!("{}raw/{}", l.url, file_name)]);
            if c != "206" || body != data[100..200] {
                fails.push(format!("{} range -> {}", l.kind, c));
            }
            if l.kind == "internet" {
                let short = l.url.replace(&l.url[l.url.len() - 17..], "abcdef/");
                let (c, _) = fetch(&[&short]);
                if c == "200" {
                    fails.push("internet accepted a wrong code".into());
                }
            }
        }
        fails
    }

    fn new_share(dir: &std::path::Path) -> Result<String, String> {
        run_share_pipeline(
            CreateShareParams {
                paths: vec![dir.to_path_buf()],
                compress_folders: false,
                compress_files: false,
                format: "zip".into(),
                password: String::new(),
                expiration_hours: 0,
                throttle_kbps: 0,
            },
            &|_| {},
        )
        .map(|(id, _)| id)
    }

    fn internet_base(id: &str) -> String {
        get_manager()
            .links_of(id)
            .iter()
            .find(|l| l.kind == "internet")
            .map(|l| l.url[..l.url.len() - 17].to_string())
            .unwrap_or_default()
    }

    /// Makes shares one after another, a few at once, then breaks the tunnel
    /// and checks that a new share replaces it for every share.
    #[test]
    #[ignore = "starts real Cloudflare tunnels"]
    fn tunnel_shares_open() {
        let rounds: usize = std::env::var("SHARE_ROUNDS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(5);
        let mut fails: Vec<String> = Vec::new();
        let mut shares: Vec<(String, String, Vec<u8>)> = Vec::new();
        let root = std::env::temp_dir().join(format!("loaf-share-live-{}", std::process::id()));
        let make = |r: usize| {
            let dir = root.join(format!("s{}", r));
            std::fs::create_dir_all(&dir).unwrap();
            let name = format!("file{}.bin", r);
            let (_, data) = make_file(&dir, &name, 300_000 + r * 1000);
            (dir, name, data)
        };

        for r in 0..rounds {
            let (dir, name, data) = make(r);
            let t = Instant::now();
            match new_share(&dir) {
                Ok(id) => {
                    eprintln!(
                        "share {} ready in {}s at {}",
                        r,
                        t.elapsed().as_secs(),
                        internet_base(&id)
                    );
                    shares.push((id, name, data));
                }
                Err(e) => fails.push(format!("share {} failed: {}", r, e)),
            }
        }

        let t = Instant::now();
        let handles: Vec<_> = (0..3)
            .map(|i| {
                let (dir, name, data) = make(100 + i);
                thread::spawn(move || new_share(&dir).map(|id| (id, name, data)))
            })
            .collect();
        for h in handles {
            match h.join().unwrap() {
                Ok(s) => shares.push(s),
                Err(e) => fails.push(format!("parallel share failed: {}", e)),
            }
        }
        eprintln!("3 parallel shares ready in {}s", t.elapsed().as_secs());

        let bases: std::collections::HashSet<String> =
            shares.iter().map(|(id, _, _)| internet_base(id)).collect();
        if bases.len() != 1 {
            fails.push(format!("shares used {} tunnels", bases.len()));
        }
        for (id, name, data) in &shares {
            fails.extend(try_share(id, name, data));
        }

        // A stopped share must not answer through the tunnel any more.
        if let Some((id, name, _)) = shares.first().cloned() {
            let url = get_manager()
                .links_of(&id)
                .iter()
                .find(|l| l.kind == "internet")
                .map(|l| l.url.clone());
            get_manager().remove_share(&id);
            shares.remove(0);
            if let Some(url) = url {
                let (c, _) = fetch(&[&format!("{}dl/{}", url, name)]);
                if c == "200" {
                    fails.push("stopped share still downloads".into());
                }
            }
        }

        share_tunnel::kill_tunnel_for_test();
        let old_base = bases.iter().next().cloned().unwrap_or_default();
        let (dir, name, data) = make(200);
        let t = Instant::now();
        match new_share(&dir) {
            Ok(id) => {
                let base = internet_base(&id);
                eprintln!(
                    "share after tunnel died ready in {}s at {}",
                    t.elapsed().as_secs(),
                    base
                );
                if base == old_base {
                    fails.push("dead tunnel was reused".into());
                }
                shares.push((id, name, data));
                for (id, name, data) in &shares {
                    if internet_base(id) != base {
                        fails.push("older share kept the dead link".into());
                    }
                    fails.extend(try_share(id, name, data));
                }
            }
            Err(e) => fails.push(format!("share after tunnel died failed: {}", e)),
        }

        for (id, _, _) in &shares {
            get_manager().remove_share(id);
        }
        let _ = std::fs::remove_dir_all(&root);
        for f in &fails {
            eprintln!("FAIL {}", f);
        }
        assert!(fails.is_empty());
    }
}
