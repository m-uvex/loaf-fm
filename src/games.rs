//! Bookshelf view support: Games-like folder detection, shelf building,
//! local Steam/Heroic library discovery, launch action detection, and
//! SteamGridDB metadata enrichment/cache.

use crate::{listing, state, util};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

const SGDB_CACHE_FILE: &str = "sgdb-cache.json";
const SGDB_TTL_SECS: u64 = 60 * 60 * 24 * 14; // 14 days

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
pub struct SgdbCacheEntry {
    pub title: Option<String>,
    pub cover: Option<String>, // local cached file path
    pub fetched_at: u64,
    pub miss: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
struct SgdbCache {
    by_key: HashMap<String, SgdbCacheEntry>,
}

static SGDB_CACHE: OnceLock<Mutex<SgdbCache>> = OnceLock::new();

fn sgdb_cache() -> &'static Mutex<SgdbCache> {
    SGDB_CACHE.get_or_init(|| Mutex::new(load_sgdb_cache()))
}

fn sgdb_cache_path() -> PathBuf {
    util::config_home().join("loaf").join(SGDB_CACHE_FILE)
}

fn sgdb_art_dir() -> PathBuf {
    util::cache_home().join("loaf").join("sgdb")
}

fn load_sgdb_cache() -> SgdbCache {
    let path = sgdb_cache_path();
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save_sgdb_cache(cache: &SgdbCache) {
    let path = sgdb_cache_path();
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    if let Ok(json) = serde_json::to_string(cache) {
        let _ = util::write_atomic(&path, json.as_bytes());
    }
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

pub fn is_games_dir(path: &Path) -> bool {
    let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    let n = name.to_lowercase();
    matches!(
        n.as_str(),
        "games"
            | "game"
            | "gaming"
            | "spiele"
            | "jeux"
            | "juegos"
            | "jogos"
            | "игры"
            | "giochi"
            | "oyunlar"
            | "spel"
            | "gry"
            | "pelit"
            | "spill"
            | "jocuri"
            | "hry"
            | "oyunlarım"
            | "roms"
            | "emulation"
            | "library"
    )
}

#[derive(Clone, Debug, Serialize)]
pub struct LaunchAction {
    pub kind: String,   // "steam", "heroic", "desktop", "exec", "file"
    pub target: String, // uri/command/path
    pub label: String,  // "Play" / "Run"
}

#[derive(Clone, Debug, Serialize)]
pub struct DiscItem {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub icon: String,
    pub system_icon: String,
    pub thumbable: bool,
    pub thumb_id: String,
    pub cover: String,      // local file path or empty
    pub display_name: String,
    pub subtitle: String,
    pub launch: Option<LaunchAction>,
    pub source: String, // "steam", "heroic", "file"
}

#[derive(Clone, Debug, Serialize)]
pub struct Shelf {
    pub name: String,
    pub path: String,
    pub items: Vec<DiscItem>,
}

#[derive(Clone, Debug, Serialize)]
pub struct BookshelfData {
    pub shelves: Vec<Shelf>,
}

#[derive(Clone, Debug, Default)]
struct SteamInstall {
    appid: String,
    name: String,
    installdir: String,
    library: PathBuf,
}

static STEAM_INDEX: OnceLock<Mutex<Option<HashMap<String, SteamInstall>>>> = OnceLock::new();
static HEROIC_INDEX: OnceLock<Mutex<Option<HashMap<String, (String, String)>>>> = OnceLock::new();

fn steam_index() -> HashMap<String, SteamInstall> {
    let m = STEAM_INDEX.get_or_init(|| Mutex::new(None));
    let mut g = m.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(v) = g.as_ref() {
        return v.clone();
    }
    let built = build_steam_index();
    *g = Some(built.clone());
    built
}

fn heroic_index() -> HashMap<String, (String, String)> {
    let m = HEROIC_INDEX.get_or_init(|| Mutex::new(None));
    let mut g = m.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(v) = g.as_ref() {
        return v.clone();
    }
    let built = build_heroic_index();
    *g = Some(built.clone());
    built
}

pub fn invalidate_library_indexes() {
    if let Some(m) = STEAM_INDEX.get() {
        *m.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }
    if let Some(m) = HEROIC_INDEX.get() {
        *m.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }
}

fn steam_library_paths() -> Vec<PathBuf> {
    let mut libs = Vec::new();
    let home = util::home();
    let candidates = [
        home.join(".steam/steam"),
        home.join(".local/share/Steam"),
        home.join(".var/app/com.valvesoftware.Steam/.local/share/Steam"),
        home.join("snap/steam/common/.local/share/Steam"),
    ];
    for root in candidates {
        let vdf = root.join("steamapps/libraryfolders.vdf");
        if vdf.is_file() {
            if let Ok(s) = fs::read_to_string(&vdf) {
                for line in s.lines() {
                    let l = line.trim();
                    if let Some(rest) = l.strip_prefix("\"path\"") {
                        let p = rest.trim().trim_matches('"').replace("\\\\", "/");
                        if !p.is_empty() {
                            libs.push(PathBuf::from(p).join("steamapps"));
                        }
                    }
                }
            }
            libs.push(root.join("steamapps"));
        }
    }
    libs.sort();
    libs.dedup();
    libs.into_iter().filter(|p| p.is_dir()).collect()
}

fn parse_acf(path: &Path) -> Option<SteamInstall> {
    let s = fs::read_to_string(path).ok()?;
    let mut appid = String::new();
    let mut name = String::new();
    let mut installdir = String::new();
    for line in s.lines() {
        let l = line.trim();
        let mut parts = l.split('"').filter(|p| !p.trim().is_empty());
        let k = parts.next().unwrap_or("");
        let v = parts.next().unwrap_or("");
        match k {
            "appid" => appid = v.to_string(),
            "name" => name = v.to_string(),
            "installdir" => installdir = v.to_string(),
            _ => {}
        }
    }
    if appid.is_empty() || installdir.is_empty() {
        return None;
    }
    Some(SteamInstall {
        appid,
        name,
        installdir,
        library: path.parent().unwrap_or(Path::new("")).to_path_buf(),
    })
}

fn build_steam_index() -> HashMap<String, SteamInstall> {
    let mut out = HashMap::new();
    for lib in steam_library_paths() {
        let Ok(rd) = fs::read_dir(&lib) else { continue };
        for e in rd.flatten() {
            let p = e.path();
            let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
            if name.starts_with("appmanifest_") && name.ends_with(".acf") {
                if let Some(inst) = parse_acf(&p) {
                    let game_dir = lib.join("common").join(&inst.installdir);
                    if let Ok(canon) = game_dir.canonicalize() {
                        out.insert(canon.to_string_lossy().to_string(), inst.clone());
                    }
                    out.insert(game_dir.to_string_lossy().to_string(), inst);
                }
            }
        }
    }
    out
}

fn build_heroic_index() -> HashMap<String, (String, String)> {
    let mut out = HashMap::new();
    let home = util::home();
    let roots = [
        home.join(".config/heroic"),
        home.join(".var/app/com.heroicgameslauncher.hgl/config/heroic"),
    ];
    for root in roots {
        let store_dir = root.join("store_cache");
        let Ok(rd) = fs::read_dir(&store_dir) else { continue };
        for e in rd.flatten() {
            let p = e.path();
            if p.extension().and_then(|x| x.to_str()) != Some("json") { continue; }
            let Ok(s) = fs::read_to_string(&p) else { continue };
            let Ok(v) = serde_json::from_str::<serde_json::Value>(&s) else { continue };
            let Some(arr) = v.as_array().or_else(|| v.get("library").and_then(|x| x.as_array())) else { continue };
            for g in arr {
                let title = g.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string();
                let app_name = g.get("app_name").or_else(|| g.get("appName")).and_then(|x| x.as_str()).unwrap_or("").to_string();
                let install_path = g.get("install").and_then(|i| i.get("install_path").or_else(|| i.get("installPath"))).and_then(|x| x.as_str()).unwrap_or("").to_string();
                if title.is_empty() || install_path.is_empty() { continue; }
                let pb = PathBuf::from(&install_path);
                let key = pb.canonicalize().unwrap_or(pb).to_string_lossy().to_string();
                out.insert(key, (title, app_name));
            }
        }
    }
    out
}

fn find_steam_install(path: &Path) -> Option<SteamInstall> {
    let idx = steam_index();
    let canon = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let key = canon.to_string_lossy().to_string();
    if let Some(v) = idx.get(&key) { return Some(v.clone()); }
    // also check parent (sometimes disc is inside installdir)
    let key2 = path.to_string_lossy().to_string();
    idx.get(&key2).cloned()
}

fn find_heroic_install(path: &Path) -> Option<(String, String)> {
    let idx = heroic_index();
    let canon = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let key = canon.to_string_lossy().to_string();
    idx.get(&key).cloned().or_else(|| idx.get(&path.to_string_lossy().to_string()).cloned())
}

fn detect_launch(path: &Path, is_dir: bool) -> Option<LaunchAction> {
    if !is_dir {
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
        if matches!(ext.as_str(), "desktop") {
            return Some(LaunchAction { kind: "desktop".into(), target: path.to_string_lossy().to_string(), label: "Run".into() });
        }
        if matches!(ext.as_str(), "appimage" | "x86_64" | "exe" | "sh") {
            return Some(LaunchAction { kind: "exec".into(), target: path.to_string_lossy().to_string(), label: "Run".into() });
        }
        return None;
    }
    if let Some(inst) = find_steam_install(path) {
        return Some(LaunchAction {
            kind: "steam".into(),
            target: format!("steam://rungameid/{}", inst.appid),
            label: "Play".into(),
        });
    }
    if let Some((_title, app_name)) = find_heroic_install(path) {
        if !app_name.is_empty() {
            return Some(LaunchAction {
                kind: "heroic".into(),
                target: format!("heroic://launch/{}", app_name),
                label: "Play".into(),
            });
        }
    }
    // Generic: single obvious executable
    let Ok(rd) = fs::read_dir(path) else { return None };
    let mut candidates: Vec<PathBuf> = Vec::new();
    for e in rd.flatten() {
        let p = e.path();
        if p.is_dir() { continue; }
        let ext = p.extension().and_then(|x| x.to_str()).unwrap_or("").to_lowercase();
        if ext == "desktop" || ext == "appimage" {
            candidates.push(p);
            continue;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if let Ok(m) = p.metadata() {
                if m.permissions().mode() & 0o111 != 0 && ext != "so" && ext != "dll" {
                    // avoid obvious non-game scripts? keep conservative
                    if ext.is_empty() || ext == "sh" || ext == "x86_64" {
                        candidates.push(p);
                    }
                }
            }
        }
    }
    if candidates.len() == 1 {
        let t = candidates.remove(0);
        let kind = if t.extension().and_then(|x| x.to_str()) == Some("desktop") { "desktop" } else { "exec" };
        return Some(LaunchAction { kind: kind.into(), target: t.to_string_lossy().to_string(), label: "Run".into() });
    }
    None
}

fn clean_name(raw: &str) -> String {
    let mut s = raw.replace(['_', '.', '-'], " ");
    s = s.split_whitespace().collect::<Vec<_>>().join(" ");
    s.trim().to_string()
}

fn sgdb_key(path: &Path, steam_appid: Option<&str>) -> String {
    if let Some(id) = steam_appid {
        return format!("steam:{id}");
    }
    format!("name:{}", clean_name(&path.file_name().and_then(|n| n.to_str()).unwrap_or("")).to_lowercase())
}

fn sgdb_api_key() -> String {
    state::get_or("sgdbApiKey", "")
}

fn fetch_sgdb_cover(query: &str, steam_appid: Option<&str>) -> Option<SgdbCacheEntry> {
    let key = sgdb_api_key();
    if key.is_empty() { return None; }
    let now = now_secs();
    let cache_key = if let Some(id) = steam_appid { format!("steam:{id}") } else { format!("name:{}", query.to_lowercase()) };
    {
        let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(e) = g.by_key.get(&cache_key) {
            if now.saturating_sub(e.fetched_at) < SGDB_TTL_SECS {
                return Some(e.clone());
            }
        }
    }

    let result = (|| -> Option<SgdbCacheEntry> {
        let client_agent = "loaf-fm/0.4";
        let (game_id, title) = if let Some(appid) = steam_appid {
            let url = format!("https://www.steamgriddb.com/api/v2/games/steam/{appid}");
            let body = curl_get_json(&url, &key, client_agent)?;
            let data = body.get("data")?;
            let id = data.get("id")?.as_i64()?.to_string();
            let name = data.get("name").and_then(|x| x.as_str()).unwrap_or(query).to_string();
            (id, name)
        } else {
            let url = format!("https://www.steamgriddb.com/api/v2/search/autocomplete/{}", url_encode(query));
            let body = curl_get_json(&url, &key, client_agent)?;
            let arr = body.get("data")?.as_array()?;
            let first = arr.first()?;
            let id = first.get("id")?.as_i64()?.to_string();
            let name = first.get("name").and_then(|x| x.as_str()).unwrap_or(query).to_string();
            (id, name)
        };

        let grid_url = format!("https://www.steamgriddb.com/api/v2/grids/game/{game_id}?dimensions=600x900,660x930,512x512&types=static");
        let body = curl_get_json(&grid_url, &key, client_agent)?;
        let arr = body.get("data")?.as_array()?;
        let first = arr.first()?;
        let img_url = first.get("url").and_then(|x| x.as_str())?;
        let cover = download_to_cache(img_url, &cache_key)?;
        Some(SgdbCacheEntry { title: Some(title), cover: Some(cover), fetched_at: now, miss: false })
    })();

    let entry = result.unwrap_or(SgdbCacheEntry { title: None, cover: None, fetched_at: now, miss: true });
    let mut g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
    g.by_key.insert(cache_key, entry.clone());
    save_sgdb_cache(&g);
    Some(entry)
}

fn curl_get_json(url: &str, bearer: &str, ua: &str) -> Option<serde_json::Value> {
    let out = std::process::Command::new("curl")
        .args(["-fsSL", "-A", ua, "-H", &format!("Authorization: Bearer {bearer}"), url])
        .output()
        .ok()?;
    if !out.status.success() { return None; }
    serde_json::from_slice(&out.stdout).ok()
}

fn download_to_cache(url: &str, key: &str) -> Option<String> {
    let dir = sgdb_art_dir();
    let _ = fs::create_dir_all(&dir);
    let ext = if url.contains(".png") { "png" } else { "jpg" };
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    use std::hash::{Hash, Hasher};
    key.hash(&mut hasher);
    let name = format!("{:x}.{ext}", hasher.finish());
    let dest = dir.join(name);
    if dest.is_file() { return Some(dest.to_string_lossy().to_string()); }
    let status = std::process::Command::new("curl")
        .args(["-fsSL", "-A", "loaf-fm/0.4", "-o"])
        .arg(&dest)
        .arg(url)
        .status()
        .ok()?;
    if !status.success() { let _ = fs::remove_file(&dest); return None; }
    Some(dest.to_string_lossy().to_string())
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            b' ' => out.push_str("%20"),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn enrich_disc(path: &Path, is_dir: bool, base_name: &str) -> (String, String, String) {
    // returns (display_name, cover_path, source). Cache-only; network refresh is separate.
    let steam = if is_dir { find_steam_install(path) } else { None };
    let heroic = if steam.is_none() && is_dir {
        find_heroic_install(path)
    } else {
        None
    };
    let source = if steam.is_some() {
        "steam"
    } else if heroic.is_some() {
        "heroic"
    } else {
        "file"
    };
    let mut display = steam
        .as_ref()
        .map(|s| s.name.clone())
        .or_else(|| heroic.as_ref().map(|h| h.0.clone()))
        .unwrap_or_else(|| base_name.to_string());
    let mut cover = String::new();

    let appid = steam.as_ref().map(|s| s.appid.as_str());
    let cache_key = sgdb_key(path, appid);
    let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(e) = g.by_key.get(&cache_key) {
        if now_secs().saturating_sub(e.fetched_at) < SGDB_TTL_SECS {
            if let Some(t) = &e.title {
                if !t.is_empty() {
                    display = t.clone();
                }
            }
            if let Some(c) = &e.cover {
                cover = c.clone();
            }
        }
    }
    (display, cover, source.to_string())
}

pub fn refresh_bookshelf_metadata(dir: &Path) {
    if sgdb_api_key().is_empty() {
        return;
    }
    let data = build_bookshelf_paths(dir);
    for (path, is_dir, base_name) in data {
        let steam = if is_dir { find_steam_install(&path) } else { None };
        let heroic = if steam.is_none() && is_dir { find_heroic_install(&path) } else { None };
        let appid = steam.as_ref().map(|s| s.appid.as_str());
        let cache_key = sgdb_key(&path, appid);
        let needs = {
            let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
            match g.by_key.get(&cache_key) {
                Some(e) => now_secs().saturating_sub(e.fetched_at) >= SGDB_TTL_SECS,
                None => true,
            }
        };
        if !needs {
            continue;
        }
        let display = steam
            .as_ref()
            .map(|s| s.name.clone())
            .or_else(|| heroic.as_ref().map(|h| h.0.clone()))
            .unwrap_or_else(|| base_name.clone());
        let query = clean_name(&display);
        let _ = fetch_sgdb_cover(&query, appid);
    }
}

fn build_bookshelf_paths(dir: &Path) -> Vec<(PathBuf, bool, String)> {
    let mut out = Vec::new();
    let Ok(rd) = fs::read_dir(dir) else { return out };
    for e in rd.flatten() {
        let p = e.path();
        let name = p
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_string();
        if name.starts_with('.') {
            continue;
        }
        if p.is_dir() {
            if let Ok(crd) = fs::read_dir(&p) {
                for c in crd.flatten() {
                    let cp = c.path();
                    let cn = cp
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("")
                        .to_string();
                    if cn.starts_with('.') {
                        continue;
                    }
                    let cdir = cp.is_dir();
                    out.push((cp, cdir, cn));
                }
            }
        } else {
            out.push((p, false, name));
        }
    }
    out
}

fn make_disc(path: &Path, is_dir: bool) -> DiscItem {
    let base_name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_string();
    let (icon, system_icon, category, thumbable) = listing::classify(&base_name, is_dir);
    let modified = fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let thumb_id = if thumbable {
        format!("{}-{}", crate::pane::hex_path(&path.to_string_lossy()), modified)
    } else {
        String::new()
    };
    let launch = detect_launch(path, is_dir);
    let (display_name, cover, source) = enrich_disc(path, is_dir, &base_name);
    let subtitle = match source.as_str() {
        "steam" => "Steam".to_string(),
        "heroic" => "Heroic".to_string(),
        _ => {
            if is_dir {
                "Folder".to_string()
            } else {
                category.to_string()
            }
        }
    };
    DiscItem {
        name: base_name,
        path: path.to_string_lossy().to_string(),
        is_dir,
        icon: icon.to_string(),
        system_icon: system_icon.to_string(),
        thumbable,
        thumb_id,
        cover,
        display_name,
        subtitle,
        launch,
        source,
    }
}

pub fn build_bookshelf(dir: &Path) -> BookshelfData {
    let mut shelves: Vec<Shelf> = Vec::new();
    let mut root_items: Vec<DiscItem> = Vec::new();

    let Ok(rd) = fs::read_dir(dir) else { return BookshelfData { shelves }; };
    let mut entries: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
    entries.sort_by(|a, b| a.file_name().unwrap_or_default().to_string_lossy().to_lowercase().cmp(&b.file_name().unwrap_or_default().to_string_lossy().to_lowercase()));

    for p in entries {
        let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
        if name.starts_with('.') { continue; }
        let is_dir = p.is_dir();
        let is_collection = is_dir
            && fs::read_dir(&p).map(|rd| rd.flatten().any(|e| {
                let n = e.file_name();
                !n.to_string_lossy().starts_with('.') && e.path().is_dir()
            })).unwrap_or(false);
        if is_collection {
            let mut items = Vec::new();
            if let Ok(crd) = fs::read_dir(&p) {
                let mut children: Vec<PathBuf> = crd.flatten().map(|e| e.path()).collect();
                children.sort_by(|a, b| a.file_name().unwrap_or_default().to_string_lossy().to_lowercase().cmp(&b.file_name().unwrap_or_default().to_string_lossy().to_lowercase()));
                for c in children {
                    let cn = c.file_name().and_then(|n| n.to_str()).unwrap_or("");
                    if cn.starts_with('.') { continue; }
                    let cdir = c.is_dir();
                    items.push(make_disc(&c, cdir));
                }
            }
            shelves.push(Shelf {
                name: name.to_string(),
                path: p.to_string_lossy().to_string(),
                items,
            });
        } else {
            root_items.push(make_disc(&p, is_dir));
        }
    }

    if !root_items.is_empty() {
        let has_dirs = root_items.iter().any(|i| i.is_dir);
        let at = if has_dirs { 0 } else { shelves.len() };
        shelves.insert(at, Shelf {
            name: String::new(),
            path: dir.to_string_lossy().to_string(),
            items: root_items,
        });
    }

    BookshelfData { shelves }
}

pub fn bookshelf_json(dir: &str) -> String {
    let p = PathBuf::from(dir);
    if !p.is_dir() { return "{\"shelves\":[]}".to_string(); }
    let data = build_bookshelf(&p);
    serde_json::to_string(&data).unwrap_or_else(|_| "{\"shelves\":[]}".to_string())
}
