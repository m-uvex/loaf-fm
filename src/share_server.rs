//! HTTP server behind a share link: serves the browser page, a JSON listing of
//! the shared tree, inline media with byte ranges, downloads, and on-demand
//! archives of any selection.

use crate::archive;
use std::collections::HashMap;
use std::fs::OpenOptions;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_MISSES_PER_MINUTE: u32 = 30;
const MAX_PASSWORD_FAILS_PER_MINUTE: u32 = 10;
const MAX_REQUEST_HEAD_BYTES: u64 = 8 * 1024;

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    let max_len = a.len().max(b.len());
    let mut diff = a.len() ^ b.len();
    for i in 0..max_len {
        let x = a.get(i).copied().unwrap_or(0);
        let y = b.get(i).copied().unwrap_or(0);
        diff |= usize::from(x ^ y);
    }
    diff == 0
}

const PAGE_HTML: &str = include_str!("share_web/index.html");
const PAGE_CSS: &str = include_str!("share_web/share.css");
const PAGE_JS: &str = include_str!("share_web/share.js");
const PAGE_FONT: &[u8] = include_bytes!("../assets/fonts/GoogleSansFlex-Regular.ttf");
const APP_ICON: &str = include_str!("../packaging/assets/icons/hicolor/scalable/apps/loaf.svg");
/// The icon's own tile and glyph fills, swapped for theme colours.
const ICON_TILE: &str = "#282a2b";
const ICON_GLYPH: &str = "#cfc6ab";

/// Page tokens the app may override. Anything else is dropped.
const THEME_TOKENS: &[&str] = &[
    "bg",
    "panel",
    "item",
    "item-hover",
    "field",
    "field-hover",
    "raised",
    "primary",
    "on-primary",
    "primary-container",
    "on-primary-container",
    "secondary-container",
    "on-secondary-container",
    "text",
    "text-muted",
    "outline",
    "outline-variant",
    "state-hover",
    "state-press",
    "folder-bg",
    "folder-fg",
    "misc-bg",
    "misc-fg",
    "viewer-accent",
    "viewer-on-accent",
];

struct PageTheme {
    css: String,
    icon: String,
}

/// Shared by every running share, so a theme change reaches open links on
/// their next load.
static PAGE_THEME: RwLock<Option<PageTheme>> = RwLock::new(None);

/// Takes `{"light": {token: colour}, "dark": {...}}` from the app.
pub fn set_theme(json: &str) {
    let value: serde_json::Value = serde_json::from_str(json).unwrap_or_default();
    *PAGE_THEME.write().unwrap() = Some(PageTheme {
        css: theme_css(&value),
        icon: theme_icon(&value),
    });
}

/// Only `#rrggbb` and `#rrggbbaa`, so no value can close the rule or load a URL.
fn hex_colour(v: Option<&serde_json::Value>) -> Option<&str> {
    let s = v?.as_str()?;
    let digits = s.strip_prefix('#')?;
    (matches!(digits.len(), 6 | 8) && digits.bytes().all(|b| b.is_ascii_hexdigit())).then_some(s)
}

fn theme_css(theme: &serde_json::Value) -> String {
    let mut css = String::new();
    for (scheme, selector) in [("light", ":root"), ("dark", ":root[data-theme=\"dark\"]")] {
        let rules: String = THEME_TOKENS
            .iter()
            .filter_map(|t| {
                let colour = hex_colour(theme.get(scheme)?.get(t))?;
                Some(format!("  --{t}: {colour};\n"))
            })
            .collect();
        if !rules.is_empty() {
            css.push_str(&format!("{selector} {{\n{rules}}}\n"));
        }
    }
    css
}

/// The app icon is a dark tile, so it takes the dark scheme's colours.
fn theme_icon(theme: &serde_json::Value) -> String {
    let dark = theme.get("dark");
    match (
        hex_colour(dark.and_then(|d| d.get("field"))),
        hex_colour(dark.and_then(|d| d.get("primary"))),
    ) {
        (Some(tile), Some(glyph)) => APP_ICON.replace(ICON_TILE, tile).replace(ICON_GLYPH, glyph),
        _ => APP_ICON.to_string(),
    }
}

/// What the share exposes. `roots` are the shared paths; when the share is a
/// single folder its contents are the top level, otherwise each root is a
/// top-level entry named after itself.
pub struct ServedTree {
    pub title: String,
    pub roots: Vec<(String, PathBuf)>,
    pub flatten_single_dir: bool,
    pub is_archive: bool,
    pub password: String,
    pub expires_at: u64,
    pub total_size: u64,
    pub archive_format: String,
}

pub struct ServerContext {
    pub tree: ServedTree,
    pub token: String,
    /// Longer code required for requests that arrive through the public tunnel.
    pub public_token: String,
    pub throttle_kbps: u32,
    pub bytes_sent: Arc<AtomicU64>,
    pub on_download: Box<dyn Fn() + Send + Sync>,
    jobs: Mutex<HashMap<String, PackJob>>,
    job_counter: AtomicU64,
    misses: Mutex<(Instant, u32)>,
    password_fails: Mutex<HashMap<String, (Instant, u32)>>,
}

#[derive(Clone)]
enum PackState {
    Working,
    Ready(PathBuf, String),
    Failed(String),
}

struct PackJob {
    state: PackState,
}

impl ServerContext {
    pub fn new(
        tree: ServedTree,
        token: String,
        public_token: String,
        throttle_kbps: u32,
        bytes_sent: Arc<AtomicU64>,
        on_download: Box<dyn Fn() + Send + Sync>,
    ) -> Self {
        Self {
            tree,
            token,
            public_token,
            throttle_kbps,
            bytes_sent,
            on_download,
            jobs: Mutex::new(HashMap::new()),
            job_counter: AtomicU64::new(0),
            misses: Mutex::new((Instant::now(), 0)),
            password_fails: Mutex::new(HashMap::new()),
        }
    }

    /// Records a request with a wrong share code. Returns true once there have
    /// been too many in the current minute, which keeps short codes from being
    /// guessed.
    fn note_miss(&self) -> bool {
        let mut m = self.misses.lock().unwrap();
        if m.0.elapsed() > Duration::from_secs(60) {
            *m = (Instant::now(), 0);
        }
        m.1 += 1;
        m.1 > MAX_MISSES_PER_MINUTE
    }

    /// Checks the password a request carries. A client that keeps getting it
    /// wrong is refused even when right, or guessing would still succeed.
    fn check_password(&self, req: &Request, client: &str) -> Password {
        let pw = self.tree.password.as_str();
        if pw.is_empty() || self.tree.is_archive {
            return Password::Accepted;
        }
        let cookie = req.cookie("loaf_key");
        let given: Vec<&str> = cookie.as_deref().into_iter().chain(req.q("k")).collect();
        if given.iter().all(|g| g.is_empty()) {
            return Password::Missing;
        }
        let mut fails = self.password_fails.lock().unwrap();
        fails.retain(|_, (since, _)| since.elapsed() < Duration::from_secs(60));
        if fails
            .get(client)
            .is_some_and(|(_, n)| *n >= MAX_PASSWORD_FAILS_PER_MINUTE)
        {
            return Password::Throttled;
        }
        if given
            .iter()
            .any(|g| constant_time_eq(g.as_bytes(), pw.as_bytes()))
        {
            return Password::Accepted;
        }
        fails
            .entry(client.to_string())
            .or_insert((Instant::now(), 0))
            .1 += 1;
        Password::Missing
    }

    /// Deletes every archive packed for visitors.
    pub fn cleanup(&self) {
        let jobs = self.jobs.lock().unwrap();
        for job in jobs.values() {
            if let PackState::Ready(path, _) = &job.state {
                if let Some(dir) = path.parent() {
                    let _ = std::fs::remove_dir_all(dir);
                }
            }
        }
    }
}

pub fn run(listener: TcpListener, ctx: Arc<ServerContext>, stop_flag: Arc<AtomicBool>) {
    listener
        .set_nonblocking(true)
        .expect("Cannot set non-blocking");
    while !stop_flag.load(Ordering::Relaxed) {
        match listener.accept() {
            Ok((stream, _)) => {
                let _ = stream.set_nonblocking(false);
                let ctx = ctx.clone();
                thread::spawn(move || handle_client(stream, ctx));
            }
            Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(50));
            }
            Err(_) => break,
        }
    }
    ctx.cleanup();
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Password {
    Accepted,
    Missing,
    Throttled,
}

/// Who password failures are counted against. Tunnel visitors all arrive from
/// loopback, so only there is the forwarded address believed. IPv6 is grouped
/// by /64 because one visitor holds the whole block.
fn client_key(peer: Option<IpAddr>, forwarded: Option<&str>) -> String {
    let addr = match peer {
        Some(p) if p.to_canonical().is_loopback() => {
            forwarded.and_then(|f| f.parse().ok()).or(peer)
        }
        _ => peer,
    };
    match addr.map(|a| a.to_canonical()) {
        Some(IpAddr::V6(v6)) => {
            let s = v6.segments();
            format!("{:x}:{:x}:{:x}:{:x}::/64", s[0], s[1], s[2], s[3])
        }
        Some(v4) => v4.to_string(),
        None => String::new(),
    }
}

struct Request {
    method: String,
    path: String,
    query: HashMap<String, Vec<String>>,
    headers: HashMap<String, String>,
}

impl Request {
    fn q(&self, key: &str) -> Option<&str> {
        self.query
            .get(key)
            .and_then(|v| v.first())
            .map(|s| s.as_str())
    }

    fn cookie(&self, key: &str) -> Option<String> {
        let raw = self.headers.get("cookie")?;
        raw.split(';').find_map(|pair| {
            let (k, v) = pair.trim().split_once('=')?;
            (k == key).then(|| url_decode(v))
        })
    }
}

fn read_bounded_line(reader: &mut BufReader<&TcpStream>, remaining: &mut u64) -> Option<String> {
    if *remaining == 0 {
        return None;
    }
    let mut buf = Vec::new();
    let n = reader
        .by_ref()
        .take(*remaining + 1)
        .read_until(b'\n', &mut buf)
        .ok()?;
    if n == 0 {
        return Some(String::new());
    }
    if (n as u64) > *remaining || !buf.ends_with(b"\n") {
        return None;
    }
    *remaining -= n as u64;
    String::from_utf8(buf).ok()
}

fn read_request(stream: &TcpStream) -> Option<Request> {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(15)));
    let mut reader = BufReader::new(stream);
    let mut remaining = MAX_REQUEST_HEAD_BYTES;
    let line = read_bounded_line(&mut reader, &mut remaining)?;
    if line.is_empty() {
        return None;
    }
    let mut parts = line.split_whitespace();
    let method = parts.next()?.to_string();
    let target = parts.next()?.to_string();

    let mut headers = HashMap::new();
    loop {
        let h = read_bounded_line(&mut reader, &mut remaining)?;
        if h.is_empty() {
            break;
        }
        let h = h.trim_end();
        if h.is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
        if headers.len() > 100 {
            return None;
        }
    }

    let (raw_path, raw_query) = target.split_once('?').unwrap_or((&target, ""));
    let mut query: HashMap<String, Vec<String>> = HashMap::new();
    for pair in raw_query.split('&').filter(|p| !p.is_empty()) {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        query.entry(url_decode(k)).or_default().push(url_decode(v));
    }
    Some(Request {
        method,
        path: raw_path.to_string(),
        query,
        headers,
    })
}

fn handle_client(mut stream: TcpStream, ctx_arc: Arc<ServerContext>) {
    let ctx = &*ctx_arc;
    let Some(req) = read_request(&stream) else {
        return;
    };
    if req.method != "GET" && req.method != "HEAD" {
        simple(&mut stream, 405, "text/plain", b"Method Not Allowed");
        return;
    }
    let head_only = req.method == "HEAD";

    let legacy = format!("/download/{}", ctx.public_token);
    if req.path == legacy || req.path == format!("{}/", legacy) {
        serve_whole_share(&mut stream, ctx, head_only);
        return;
    }

    // The share lives at /<code>/. Codes are typed by hand, so case is
    // ignored, and wrong guesses are rate limited. Cloudflare stamps every
    // tunnelled request with CF-Ray, so those must use the long code while
    // direct network visitors may use the short one.
    let via_tunnel =
        req.headers.contains_key("cf-ray") || req.headers.contains_key("cf-connecting-ip");
    let rest = req.path.trim_start_matches('/');
    let (code, sub) = rest.split_once('/').unwrap_or((rest, ""));
    let canonical = if code.eq_ignore_ascii_case(&ctx.public_token) {
        Some(ctx.public_token.as_str())
    } else if !via_tunnel && code.eq_ignore_ascii_case(&ctx.token) {
        Some(ctx.token.as_str())
    } else {
        None
    };
    let Some(canonical) = canonical else {
        if code != "favicon.ico" && ctx.note_miss() {
            simple(
                &mut stream,
                429,
                "text/plain",
                b"Too many attempts, try again later",
            );
        } else {
            simple(&mut stream, 404, "text/plain", b"Not Found");
        }
        return;
    };
    if !rest.contains('/') || code != canonical {
        redirect(&mut stream, &format!("/{}/{}", canonical, sub));
        return;
    }

    match sub {
        "" => asset(
            &mut stream,
            "text/html; charset=utf-8",
            PAGE_HTML.as_bytes(),
            head_only,
        ),
        "share.css" => asset(
            &mut stream,
            "text/css; charset=utf-8",
            PAGE_CSS.as_bytes(),
            head_only,
        ),
        "share.js" => asset(
            &mut stream,
            "text/javascript; charset=utf-8",
            PAGE_JS.as_bytes(),
            head_only,
        ),
        "font.ttf" => asset(&mut stream, "font/ttf", PAGE_FONT, head_only),
        "theme.css" => {
            let css = PAGE_THEME
                .read()
                .unwrap()
                .as_ref()
                .map(|t| t.css.clone())
                .unwrap_or_default();
            asset(
                &mut stream,
                "text/css; charset=utf-8",
                css.as_bytes(),
                head_only,
            )
        }
        "icon.svg" => {
            let icon = PAGE_THEME
                .read()
                .unwrap()
                .as_ref()
                .map(|t| t.icon.clone())
                .unwrap_or_else(|| APP_ICON.to_string());
            asset(&mut stream, "image/svg+xml", icon.as_bytes(), head_only)
        }
        _ => serve_protected(&mut stream, &ctx_arc, &req, sub, head_only),
    }
}

fn serve_protected(
    stream: &mut TcpStream,
    ctx_arc: &Arc<ServerContext>,
    req: &Request,
    sub: &str,
    head_only: bool,
) {
    let ctx = &**ctx_arc;
    let client = client_key(
        stream.peer_addr().ok().map(|a| a.ip()),
        req.headers.get("cf-connecting-ip").map(String::as_str),
    );
    let password = ctx.check_password(req, &client);
    if password == Password::Throttled {
        simple(
            stream,
            429,
            "text/plain",
            b"Too many attempts, try again later",
        );
        return;
    }
    let unlocked = password == Password::Accepted;
    match sub {
        "api/info" => api_info(stream, ctx, unlocked),
        _ if !unlocked => simple(stream, 401, "text/plain", b"Locked"),
        "api/list" => api_list(stream, ctx, req),
        "api/pack" => api_pack(stream, ctx_arc, req),
        "api/job" => api_job(stream, ctx, req),
        "all" => serve_whole_share(stream, ctx, head_only),
        _ => {
            if let Some(rel) = sub.strip_prefix("raw/") {
                serve_path(stream, ctx, req, &url_decode(rel), false, head_only);
            } else if let Some(rel) = sub.strip_prefix("dl/") {
                serve_path(stream, ctx, req, &url_decode(rel), true, head_only);
            } else if let Some(id) = sub.strip_prefix("pack/") {
                serve_pack(stream, ctx, req, id, head_only);
            } else {
                simple(stream, 404, "text/plain", b"Not Found");
            }
        }
    }
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn api_info(stream: &mut TcpStream, ctx: &ServerContext, unlocked: bool) {
    let t = &ctx.tree;
    let body = serde_json::json!({
        "title": t.title,
        "isArchive": t.is_archive,
        "locked": !unlocked,
        "expiresAt": t.expires_at,
        "now": now_secs(),
        "totalSize": t.total_size,
        "rootIsDir": t.flatten_single_dir,
        "archiveFormat": t.archive_format,
    });
    json(stream, &body);
}

/// Maps a share-relative path to a real path, refusing anything that leaves the
/// shared roots.
fn resolve(tree: &ServedTree, rel: &str) -> Option<PathBuf> {
    let mut parts = Vec::new();
    for comp in Path::new(rel.trim_matches('/')).components() {
        match comp {
            Component::Normal(p) => parts.push(p.to_os_string()),
            Component::CurDir => {}
            _ => return None,
        }
    }

    let (root, rest) = if tree.flatten_single_dir {
        (tree.roots.first()?.1.clone(), &parts[..])
    } else {
        let first = parts.first()?.to_string_lossy().to_string();
        let root = tree.roots.iter().find(|(n, _)| *n == first)?.1.clone();
        (root, &parts[1..])
    };

    let mut full = root.clone();
    for p in rest {
        full.push(p);
    }
    let canon_root = root.canonicalize().ok()?;
    let canon = full.canonicalize().ok()?;
    canon.starts_with(&canon_root).then_some(canon)
}

fn entry_json(name: &str, path: &Path) -> Option<serde_json::Value> {
    let meta = std::fs::metadata(path).ok()?;
    let mtime = meta
        .modified()
        .ok()
        .and_then(|m| m.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let is_dir = meta.is_dir();
    let children = if is_dir {
        std::fs::read_dir(path).map(|r| r.count()).unwrap_or(0)
    } else {
        0
    };
    Some(serde_json::json!({
        "name": name,
        "dir": is_dir,
        "size": if is_dir { 0 } else { meta.len() },
        "mtime": mtime,
        "mime": if is_dir { "inode/directory" } else { mime_for(name) },
        "children": children,
    }))
}

fn api_list(stream: &mut TcpStream, ctx: &ServerContext, req: &Request) {
    let tree = &ctx.tree;
    let rel = req.q("path").unwrap_or("").trim_matches('/').to_string();
    let mut entries = Vec::new();

    if rel.is_empty() && !tree.flatten_single_dir {
        for (name, path) in &tree.roots {
            if let Some(e) = entry_json(name, path) {
                entries.push(e);
            }
        }
    } else {
        let Some(dir) = resolve(tree, &rel) else {
            simple(stream, 404, "text/plain", b"Not Found");
            return;
        };
        let Ok(rd) = std::fs::read_dir(&dir) else {
            simple(stream, 403, "text/plain", b"Unreadable");
            return;
        };
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            if let Some(v) = entry_json(&name, &e.path()) {
                entries.push(v);
            }
        }
    }
    json(
        stream,
        &serde_json::json!({ "path": rel, "entries": entries }),
    );
}

fn api_pack(stream: &mut TcpStream, ctx: &Arc<ServerContext>, req: &Request) {
    let rels: Vec<String> = req.query.get("p").cloned().unwrap_or_default();
    let format = match req.q("format").unwrap_or("zip") {
        "7z" => "7z",
        "tar.gz" => "tar.gz",
        _ => "zip",
    };

    let mut items: Vec<PathBuf> = Vec::new();
    if rels.is_empty() || rels.iter().all(|r| r.trim_matches('/').is_empty()) {
        if ctx.tree.flatten_single_dir {
            if let Some((_, p)) = ctx.tree.roots.first() {
                items.push(p.clone());
            }
        } else {
            items.extend(ctx.tree.roots.iter().map(|(_, p)| p.clone()));
        }
    } else {
        for r in &rels {
            match resolve(&ctx.tree, r) {
                Some(p) => items.push(p),
                None => {
                    simple(stream, 404, "text/plain", b"Not Found");
                    return;
                }
            }
        }
    }
    // The archiver stores members relative to one parent, so the selection has
    // to share a directory.
    let parent = items
        .first()
        .and_then(|p| p.parent())
        .map(Path::to_path_buf);
    if items.is_empty()
        || items
            .iter()
            .any(|p| p.parent().map(Path::to_path_buf) != parent)
    {
        simple(stream, 400, "text/plain", b"Selection must share a folder");
        return;
    }

    let base = if items.len() == 1 {
        items[0]
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| ctx.tree.title.clone())
    } else {
        ctx.tree.title.clone()
    };
    let name = format!("{}.{}", base, format);

    let n = ctx.job_counter.fetch_add(1, Ordering::SeqCst);
    let id = format!("{:x}{:x}", n, now_secs());
    ctx.jobs.lock().unwrap().insert(
        id.clone(),
        PackJob {
            state: PackState::Working,
        },
    );

    let dir = std::env::temp_dir().join(format!("loaf-share-pack-{}-{}", std::process::id(), id));
    let target = dir.join(&name);
    let ctx = ctx.clone();
    let job_id = id.clone();
    let fmt = format.to_string();
    thread::spawn(move || {
        let _ = std::fs::create_dir_all(&dir);
        let res = archive::compress(&target, &items, &fmt, "", &|| false);
        let state = match res {
            Ok(()) => PackState::Ready(target, name),
            Err(e) => {
                let _ = std::fs::remove_dir_all(&dir);
                PackState::Failed(e.to_string())
            }
        };
        if let Some(job) = ctx.jobs.lock().unwrap().get_mut(&job_id) {
            job.state = state;
        }
    });

    json(stream, &serde_json::json!({ "job": id }));
}

fn api_job(stream: &mut TcpStream, ctx: &ServerContext, req: &Request) {
    let id = req.q("id").unwrap_or("");
    let state = ctx.jobs.lock().unwrap().get(id).map(|j| j.state.clone());
    let body = match state {
        None => serde_json::json!({ "state": "missing" }),
        Some(PackState::Working) => serde_json::json!({ "state": "working" }),
        Some(PackState::Ready(path, name)) => serde_json::json!({
            "state": "ready",
            "name": name,
            "size": std::fs::metadata(path).map(|m| m.len()).unwrap_or(0),
        }),
        Some(PackState::Failed(e)) => serde_json::json!({ "state": "failed", "error": e }),
    };
    json(stream, &body);
}

fn serve_pack(stream: &mut TcpStream, ctx: &ServerContext, req: &Request, id: &str, head: bool) {
    let state = ctx.jobs.lock().unwrap().get(id).map(|j| j.state.clone());
    match state {
        Some(PackState::Ready(path, name)) => {
            send_file(stream, ctx, req, &path, &name, true, head);
        }
        _ => simple(stream, 404, "text/plain", b"Not Found"),
    }
}

fn serve_whole_share(stream: &mut TcpStream, ctx: &ServerContext, head: bool) {
    let tree = &ctx.tree;
    let Some((name, path)) = tree.roots.first() else {
        simple(stream, 404, "text/plain", b"Not Found");
        return;
    };
    if tree.roots.len() == 1 && path.is_file() {
        let dummy = Request {
            method: "GET".into(),
            path: String::new(),
            query: HashMap::new(),
            headers: HashMap::new(),
        };
        send_file(stream, ctx, &dummy, path, name, true, head);
    } else {
        redirect(stream, &format!("/{}/", ctx.public_token));
    }
}

fn serve_path(
    stream: &mut TcpStream,
    ctx: &ServerContext,
    req: &Request,
    rel: &str,
    attachment: bool,
    head: bool,
) {
    let Some(path) = resolve(&ctx.tree, rel) else {
        simple(stream, 404, "text/plain", b"Not Found");
        return;
    };
    if !path.is_file() {
        simple(stream, 404, "text/plain", b"Not a file");
        return;
    }
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    send_file(stream, ctx, req, &path, &name, attachment, head);
}

fn parse_range(header: &str, total: u64) -> Option<(u64, u64)> {
    let spec = header.strip_prefix("bytes=")?.split(',').next()?.trim();
    let (a, b) = spec.split_once('-')?;
    if total == 0 {
        return None;
    }
    let (start, end) = if a.is_empty() {
        let suffix: u64 = b.parse().ok()?;
        (total.saturating_sub(suffix), total - 1)
    } else {
        let start: u64 = a.parse().ok()?;
        let end = if b.is_empty() {
            total - 1
        } else {
            b.parse::<u64>().ok()?.min(total - 1)
        };
        (start, end)
    };
    (start <= end && start < total).then_some((start, end))
}

fn send_file(
    stream: &mut TcpStream,
    ctx: &ServerContext,
    req: &Request,
    path: &Path,
    name: &str,
    attachment: bool,
    head: bool,
) {
    let Ok(mut file) = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
    else {
        simple(stream, 500, "text/plain", b"Cannot open file");
        return;
    };
    let Ok(meta) = file.metadata() else {
        simple(stream, 500, "text/plain", b"Cannot inspect file");
        return;
    };
    if !meta.is_file() {
        simple(stream, 403, "text/plain", b"Not a regular file");
        return;
    }
    let total = meta.len();
    let range = req.headers.get("range").and_then(|r| parse_range(r, total));
    if req.headers.contains_key("range") && range.is_none() && total > 0 {
        let resp = format!(
            "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            total
        );
        let _ = stream.write_all(resp.as_bytes());
        return;
    }
    let (start, end) = range.unwrap_or((0, total.saturating_sub(1)));
    let len = if total == 0 { 0 } else { end - start + 1 };

    let disposition = if attachment { "attachment" } else { "inline" };
    let ascii_name: String = name
        .chars()
        .map(|c| {
            if c.is_ascii() && c != '"' && c != '\\' && !c.is_control() {
                c
            } else {
                '_'
            }
        })
        .collect();
    let mut headers = String::new();
    if range.is_some() {
        headers.push_str("HTTP/1.1 206 Partial Content\r\n");
        headers.push_str(&format!(
            "Content-Range: bytes {}-{}/{}\r\n",
            start, end, total
        ));
    } else {
        headers.push_str("HTTP/1.1 200 OK\r\n");
    }
    headers.push_str(&format!(
        "Content-Type: {}\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\n\
         Content-Disposition: {}; filename=\"{}\"; filename*=UTF-8''{}\r\n\
         X-Content-Type-Options: nosniff\r\n{}Connection: close\r\n\r\n",
        if attachment {
            "application/octet-stream"
        } else {
            mime_for(name)
        },
        len,
        disposition,
        ascii_name,
        url_encode(name),
        if mime_for(name).contains("svg") {
            "Content-Security-Policy: sandbox\r\n"
        } else {
            ""
        }
    ));
    if stream.write_all(headers.as_bytes()).is_err() || head || len == 0 {
        return;
    }
    if attachment && start == 0 {
        (ctx.on_download)();
    }
    if file.seek(SeekFrom::Start(start)).is_err() {
        return;
    }

    let mut remaining = len;
    let mut buf = vec![0u8; 64 * 1024];
    while remaining > 0 {
        let begin = Instant::now();
        let want = remaining.min(buf.len() as u64) as usize;
        let n = match file.read(&mut buf[..want]) {
            Ok(0) | Err(_) => break,
            Ok(n) => n,
        };
        if stream.write_all(&buf[..n]).is_err() {
            break;
        }
        remaining -= n as u64;
        ctx.bytes_sent.fetch_add(n as u64, Ordering::Relaxed);
        if ctx.throttle_kbps > 0 {
            let target =
                Duration::from_micros((n as u64) * 1_000_000 / (ctx.throttle_kbps as u64 * 1000));
            let elapsed = begin.elapsed();
            if target > elapsed {
                thread::sleep(target - elapsed);
            }
        }
    }
}

fn status_text(code: u16) -> &'static str {
    match code {
        200 => "OK",
        302 => "Found",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        429 => "Too Many Requests",
        _ => "Internal Server Error",
    }
}

fn simple(stream: &mut TcpStream, code: u16, ctype: &str, body: &[u8]) {
    let head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
        code,
        status_text(code),
        ctype,
        body.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(body);
}

fn asset(stream: &mut TcpStream, ctype: &str, body: &[u8], head: bool) {
    let h = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: {}\r\nContent-Length: {}\r\nCache-Control: no-cache\r\n\
         Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",
        ctype,
        body.len()
    );
    let _ = stream.write_all(h.as_bytes());
    if !head {
        let _ = stream.write_all(body);
    }
}

fn json(stream: &mut TcpStream, v: &serde_json::Value) {
    let body = serde_json::to_vec(v).unwrap_or_default();
    simple(stream, 200, "application/json", &body);
}

fn redirect(stream: &mut TcpStream, to: &str) {
    let resp = format!(
        "HTTP/1.1 302 Found\r\nLocation: {}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        to
    );
    let _ = stream.write_all(resp.as_bytes());
}

fn url_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or("");
                match u8::from_str_radix(hex, 16) {
                    Ok(b) => {
                        out.push(b);
                        i += 3;
                        continue;
                    }
                    Err(_) => out.push(b'%'),
                }
            }
            b'+' => out.push(b' '),
            b => out.push(b),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}

pub fn mime_for(name: &str) -> &'static str {
    let ext = name.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "ico" => "image/x-icon",
        "mp4" | "m4v" => "video/mp4",
        "webm" => "video/webm",
        "mkv" => "video/x-matroska",
        "mov" => "video/quicktime",
        "ogv" => "video/ogg",
        "mp3" => "audio/mpeg",
        "m4a" | "aac" => "audio/mp4",
        "flac" => "audio/flac",
        "wav" => "audio/wav",
        "ogg" | "oga" => "audio/ogg",
        "opus" => "audio/opus",
        "pdf" => "application/pdf",
        "zip" => "application/zip",
        "7z" => "application/x-7z-compressed",
        "gz" | "tgz" => "application/gzip",
        "json" => "application/json",
        "html" | "htm" | "xml" | "txt" | "md" | "markdown" | "rs" | "py" | "js" | "ts" | "tsx"
        | "jsx" | "css" | "qml" | "c" | "h" | "cpp" | "hpp" | "go" | "java" | "kt" | "sh"
        | "toml" | "yaml" | "yml" | "ini" | "conf" | "cfg" | "log" | "csv" | "nix" | "lua"
        | "rb" | "php" | "sql" | "srt" | "vtt" => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn context(password: &str) -> ServerContext {
        ServerContext::new(
            ServedTree {
                title: String::new(),
                roots: Vec::new(),
                flatten_single_dir: false,
                is_archive: false,
                password: password.into(),
                expires_at: 0,
                total_size: 0,
                archive_format: "zip".into(),
            },
            "short".into(),
            "long".into(),
            0,
            Arc::new(AtomicU64::new(0)),
            Box::new(|| {}),
        )
    }

    fn attempt(password: &str) -> Request {
        Request {
            method: "GET".into(),
            path: String::new(),
            query: HashMap::from([("k".to_string(), vec![password.to_string()])]),
            headers: HashMap::new(),
        }
    }

    #[test]
    fn theme_values_other_than_hex_colours_are_dropped() {
        let css = theme_css(&json!({
            "light": {
                "bg": "#aabbcc",
                "panel": "red;} body{display:none",
                "item": "url(https://example.com/x)",
                "field": "#abc",
                "text": "#gggggg",
                "unknown-token": "#000000",
            },
            "dark": { "state-hover": "#11223344" },
        }));
        assert_eq!(
            css,
            ":root {\n  --bg: #aabbcc;\n}\n:root[data-theme=\"dark\"] {\n  --state-hover: #11223344;\n}\n"
        );
        assert_eq!(theme_css(&json!(null)), "");
    }

    #[test]
    fn icon_takes_theme_colours_only_when_both_are_valid() {
        let tinted = theme_icon(&json!({ "dark": { "field": "#102030", "primary": "#405060" } }));
        assert!(tinted.contains("#102030") && tinted.contains("#405060"));
        assert!(!tinted.contains(ICON_TILE) && !tinted.contains(ICON_GLYPH));
        let kept = theme_icon(&json!({ "dark": { "field": "\"/><script>" } }));
        assert_eq!(kept, APP_ICON);
    }

    #[test]
    fn wrong_passwords_lock_out_only_the_guesser() {
        let ctx = context("secret");
        assert_eq!(
            ctx.check_password(&attempt("secret"), "a"),
            Password::Accepted
        );
        assert_eq!(ctx.check_password(&attempt(""), "a"), Password::Missing);
        for _ in 0..MAX_PASSWORD_FAILS_PER_MINUTE {
            assert_eq!(ctx.check_password(&attempt("nope"), "a"), Password::Missing);
        }
        assert_eq!(
            ctx.check_password(&attempt("secret"), "a"),
            Password::Throttled
        );
        assert_eq!(
            ctx.check_password(&attempt("secret"), "b"),
            Password::Accepted
        );
    }

    #[test]
    fn forwarded_address_is_trusted_from_loopback_only() {
        let ip = |s: &str| Some(s.parse::<IpAddr>().unwrap());
        assert_eq!(
            client_key(ip("127.0.0.1"), Some("203.0.113.9")),
            "203.0.113.9"
        );
        assert_eq!(
            client_key(ip("192.168.1.5"), Some("203.0.113.9")),
            "192.168.1.5"
        );
        assert_eq!(
            client_key(ip("127.0.0.1"), Some("2001:db8:1:2:3:4:5:6")),
            "2001:db8:1:2::/64"
        );
    }

    #[test]
    fn constant_time_eq_and_bounded_request_head() {
        assert!(constant_time_eq(b"secret", b"secret"));
        assert!(!constant_time_eq(b"secret", b"secrex"));
        assert!(!constant_time_eq(b"secret", b"sec"));

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let sender = thread::spawn(move || {
            let mut client = TcpStream::connect(addr).unwrap();
            let oversized = vec![b'A'; (MAX_REQUEST_HEAD_BYTES as usize) + 512];
            let _ = client.write_all(&oversized);
        });
        let (server_stream, _) = listener.accept().unwrap();
        assert!(read_request(&server_stream).is_none());
        let _ = sender.join();
    }
}
