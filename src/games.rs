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

const SGDB_AGENT: &str = "loaf-fm/0.6";
const SGDB_CACHE_FILE: &str = "sgdb-cache.json";
const SGDB_TTL_SECS: u64 = 60 * 60 * 24 * 14; // 14 days
const SGDB_MISS_TTL_SECS: u64 = 60 * 60 * 24; // retry misses daily

fn sgdb_entry_fresh(e: &SgdbCacheEntry, now: u64) -> bool {
    let ttl = if e.miss {
        SGDB_MISS_TTL_SECS
    } else {
        SGDB_TTL_SECS
    };
    now.saturating_sub(e.fetched_at) < ttl
}

fn sgdb_entry_usable(e: &SgdbCacheEntry, now: u64) -> bool {
    if !sgdb_entry_fresh(e, now) {
        return false;
    }
    match &e.cover {
        Some(c) => Path::new(c).is_file(),
        None => true,
    }
}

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

/// "Games" as people name the folder, in the languages Loaf users have.
const GAME_WORDS: &[&str] = &[
    "game",
    "games",
    "gaming",
    "videogame",
    "videogames",
    "spiele",
    "jeux",
    "juegos",
    "jogos",
    "игры",
    "giochi",
    "oyun",
    "oyunlar",
    "oyunlarım",
    "spel",
    "gry",
    "pelit",
    "spill",
    "jocuri",
    "hry",
];

/// Say "games" wherever they stand in a name: "ROMs (USA)", "Steam Library".
const GAME_WORDS_ANYWHERE: &[&str] = &[
    "games",
    "roms",
    "emulation",
    "emulator",
    "emulators",
    "steam",
    "steamapps",
    "steamlibrary",
];

/// Libraries and launchers. These say "games" only as the whole name,
/// compared without spaces and dashes, and so do the ROM folders below.
const LIBRARY_FOLDERS: &[&str] = &[
    "library",
    "libraries",
    "lutris",
    "heroic",
    "gog",
    "goggalaxy",
    "epicgames",
    "epicgamesstore",
    "itch",
    "itchio",
    "playnite",
    "battlenet",
    "ubisoft",
    "ubisoftconnect",
];

/// Emulators and consoles, whose folders hold ROMs.
const ROM_FOLDERS: &[&str] = &[
    "rom",
    "emu",
    "isos",
    "emudeck",
    "retrodeck",
    "retroarch",
    "retropie",
    "batocera",
    "recalbox",
    "pcsx2",
    "rpcs3",
    "duckstation",
    "ppsspp",
    "yuzu",
    "ryujinx",
    "citra",
    "cemu",
    "mame",
    "scummvm",
    "dosbox",
    "arcade",
    "nintendo",
    "nes",
    "famicom",
    "snes",
    "superfamicom",
    "supernintendo",
    "n64",
    "nintendo64",
    "gamecube",
    "wii",
    "wiiu",
    "nintendoswitch",
    "gameboy",
    "gameboycolor",
    "gameboyadvance",
    "gbc",
    "gba",
    "nds",
    "nintendods",
    "3ds",
    "nintendo3ds",
    "playstation",
    "playstation2",
    "playstation3",
    "psx",
    "ps1",
    "ps2",
    "ps3",
    "ps4",
    "psp",
    "psvita",
    "xbox",
    "xbox360",
    "sega",
    "megadrive",
    "segagenesis",
    "segasaturn",
    "mastersystem",
    "gamegear",
    "dreamcast",
    "atari",
    "atari2600",
    "amiga",
    "commodore64",
];

/// ROM files whose extension means nothing else.
const ROM_EXTS: &[&str] = &[
    "nes", "fds", "unf", "sfc", "smc", "gb", "gbc", "gba", "nds", "dsi", "3ds", "cia", "cci",
    "cxi", "3dsx", "n64", "z64", "v64", "gcm", "gcz", "rvz", "wbfs", "wia", "wux", "wua", "nsp",
    "xci", "nsz", "xcz", "smd", "sms", "gg", "32x", "gdi", "cdi", "chd", "cso", "pbp", "pce",
    "ngp", "ngc", "wsc", "lnx", "a26", "a52", "a78",
];

/// Also ROMs, but only inside a ROM folder: they are ordinary files elsewhere.
const ROM_EXTS_IN_ROM_FOLDERS: &[&str] = &["iso", "cue", "zip", "7z", "gen", "wad", "ws"];

fn folder_name(path: &Path) -> String {
    path.file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_lowercase()
}

fn name_words(name: &str) -> Vec<&str> {
    name.split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect()
}

/// Named "Games", or ending in it ("PC Games", "old-games"), but not
/// "Game of Thrones".
fn is_games_name(name: &str) -> bool {
    name_words(name)
        .last()
        .is_some_and(|w| GAME_WORDS.contains(w))
}

fn is_gaming_name(name: &str) -> bool {
    let words = name_words(name);
    is_games_name(name)
        || words.iter().any(|w| GAME_WORDS_ANYWHERE.contains(w))
        || LIBRARY_FOLDERS.contains(&words.concat().as_str())
        || ROM_FOLDERS.contains(&words.concat().as_str())
}

/// Whether this folder holds ROMs: "roms" or "emulation" is in its path, or
/// it is named after a console.
fn in_rom_folder(dir: &Path) -> bool {
    dir.ancestors().take(4).any(|a| {
        name_words(&folder_name(a))
            .iter()
            .any(|w| matches!(*w, "rom" | "roms" | "isos" | "emulation"))
    }) || ROM_FOLDERS.contains(&name_words(&folder_name(dir)).concat().as_str())
}

/// Whether the bookshelf view is offered here: any folder named after games,
/// ROMs, emulators, consoles or launchers, a folder of ROMs per console, and
/// Steam libraries whatever they are called.
pub fn offers_bookshelf(path: &Path) -> bool {
    if crate::network::is_remote_path(path) {
        return false;
    }
    // What sits in Steam's "common" is a single game, whatever its name.
    if path
        .parent()
        .is_some_and(|p| p.ends_with("steamapps/common"))
    {
        return false;
    }
    is_gaming_name(&folder_name(path))
        || path
            .parent()
            .is_some_and(|p| name_words(&folder_name(p)).contains(&"roms"))
        || steam_common(path).is_some()
}

/// The games folder directly in `home`, which opens as a bookshelf.
pub fn is_home_games(path: &Path, home: &Path) -> bool {
    path.parent() == Some(home) && offers_bookshelf(path) && is_games_name(&folder_name(path))
}

fn is_rom(path: &Path, rom_folder: bool) -> bool {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_lowercase();
    (ROM_EXTS.contains(&ext.as_str())
        || rom_folder && ROM_EXTS_IN_ROM_FOLDERS.contains(&ext.as_str()))
        && path.is_file()
}

/// A ROM's title: no extension and no "(USA)" or "[!]" tags.
fn rom_title(file_name: &str) -> String {
    let stem = file_name.rsplit_once('.').map_or(file_name, |(s, _)| s);
    let mut depth = 0i32;
    let mut out = String::new();
    for c in stem.chars() {
        match c {
            '(' | '[' => depth += 1,
            ')' | ']' => depth = (depth - 1).max(0),
            _ if depth == 0 => out.push(if c == '_' { ' ' } else { c }),
            _ => {}
        }
    }
    let title = out.split_whitespace().collect::<Vec<_>>().join(" ");
    if title.is_empty() {
        stem.to_string()
    } else {
        title
    }
}

fn rom_disc(path: &Path) -> DiscItem {
    let mut d = make_disc(path, false);
    if d.display_name == d.name {
        d.display_name = rom_title(&d.name);
    }
    d.subtitle = "ROM".into();
    // Opens in whatever emulator the system uses for it.
    d.launch = Some(LaunchAction {
        kind: "file".into(),
        target: d.path.clone(),
        label: "Play".into(),
    });
    d
}

fn roms_in(dir: &Path) -> Vec<DiscItem> {
    let rom_folder = in_rom_folder(dir);
    sorted_children(dir)
        .iter()
        .filter(|p| is_rom(p, rom_folder))
        .map(|p| rom_disc(p))
        .collect()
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
    pub cover: String, // local file path or empty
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
    /// Immediate children of the current dir that the shelves account for.
    pub shelved: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct GameExec {
    pub name: String,
    pub path: String,
    pub rel: String,
    pub platform: String, // "steam", "heroic", "linux", "windows", "desktop", "script"
    pub size: u64,
    pub launch: LaunchAction,
}

#[derive(Clone, Debug, Serialize)]
pub struct GameInfo {
    pub is_game: bool,
    pub title: String,
    pub cover: String,
    pub source: String,
    pub execs: Vec<GameExec>,
}

#[derive(Clone, Debug, Default)]
struct SteamInstall {
    appid: String,
    name: String,
    installdir: String,
}

static STEAM_INDEX: OnceLock<Mutex<Option<HashMap<String, SteamInstall>>>> = OnceLock::new();
#[derive(Clone, Debug, Default)]
struct HeroicInstall {
    title: String,
    app_name: String,
    runner: String,
}

impl HeroicInstall {
    fn launch_action(&self) -> Option<LaunchAction> {
        (!self.app_name.is_empty()).then(|| LaunchAction {
            kind: "heroic".into(),
            target: format!("heroic://launch/{}/{}", self.runner, self.app_name),
            label: "Play".into(),
        })
    }
}

type HeroicIndex = HashMap<String, HeroicInstall>;
static HEROIC_INDEX: OnceLock<Mutex<Option<HeroicIndex>>> = OnceLock::new();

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

fn heroic_index() -> HeroicIndex {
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

pub fn warm_library_indexes() {
    let _ = steam_index();
    let _ = heroic_index();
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
    for p in &mut libs {
        if let Ok(canon) = fs::canonicalize(&*p) {
            *p = canon;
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

fn build_heroic_index() -> HeroicIndex {
    let mut out = HeroicIndex::new();
    let home = util::home();
    for root in [
        home.join(".config/heroic"),
        home.join(".var/app/com.heroicgameslauncher.hgl/config/heroic"),
    ] {
        read_heroic_installs(&root, &mut out);
    }
    out
}

fn read_json(path: &Path) -> Option<serde_json::Value> {
    serde_json::from_str(&fs::read_to_string(path).ok()?).ok()
}

fn json_str<'a>(v: &'a serde_json::Value, keys: &[&str]) -> &'a str {
    keys.iter()
        .find_map(|k| v.get(k).and_then(|x| x.as_str()))
        .unwrap_or("")
}

fn is_dlc(v: &serde_json::Value) -> bool {
    v.get("is_dlc").and_then(|x| x.as_bool()).unwrap_or(false)
}

fn add_heroic_install(
    out: &mut HeroicIndex,
    install_path: &str,
    title: &str,
    app_name: &str,
    runner: &str,
) {
    if install_path.is_empty() {
        return;
    }
    let pb = PathBuf::from(install_path);
    let title = match title {
        "" => pb.file_name().and_then(|n| n.to_str()).unwrap_or(""),
        t => t,
    }
    .to_string();
    let key = pb
        .canonicalize()
        .unwrap_or(pb)
        .to_string_lossy()
        .to_string();
    out.insert(
        key,
        HeroicInstall {
            title,
            app_name: app_name.to_string(),
            runner: runner.to_string(),
        },
    );
}

/// Each store's installed list says what is on disk. The library caches can
/// lag behind it, so they only supply titles.
fn read_heroic_installs(root: &Path, out: &mut HeroicIndex) {
    let mut titles = HashMap::new();
    for (file, runner) in [
        ("legendary_library.json", "legendary"),
        ("gog_library.json", "gog"),
        ("nile_library.json", "nile"),
    ] {
        let Some(v) = read_json(&root.join("store_cache").join(file)) else {
            continue;
        };
        let Some(games) = ["library", "games"]
            .iter()
            .find_map(|k| v.get(k).and_then(|x| x.as_array()))
        else {
            continue;
        };
        for g in games {
            let app_name = json_str(g, &["app_name", "appName"]);
            let title = json_str(g, &["title"]);
            titles.insert((runner, app_name.to_string()), title.to_string());
        }
    }

    // Epic's list is an object keyed by app name.
    let epic = read_json(&root.join("legendaryConfig/legendary/installed.json"));
    for (app_name, g) in epic
        .as_ref()
        .and_then(|v| v.as_object())
        .into_iter()
        .flatten()
    {
        if !is_dlc(g) {
            let path = json_str(g, &["install_path"]);
            add_heroic_install(out, path, json_str(g, &["title"]), app_name, "legendary");
        }
    }

    for (file, runner, app_key, path_key) in [
        ("gog_store/installed.json", "gog", "appName", "install_path"),
        ("nile_config/nile/installed.json", "nile", "id", "path"),
    ] {
        let Some(v) = read_json(&root.join(file)) else {
            continue;
        };
        let Some(games) = v.get("installed").unwrap_or(&v).as_array() else {
            continue;
        };
        for g in games.iter().filter(|g| !is_dlc(g)) {
            let app_name = json_str(g, &[app_key]);
            let title = titles
                .get(&(runner, app_name.to_string()))
                .map(String::as_str)
                .unwrap_or("");
            add_heroic_install(out, json_str(g, &[path_key]), title, app_name, runner);
        }
    }
}

fn find_steam_install(path: &Path) -> Option<SteamInstall> {
    let canon = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let key = canon.to_string_lossy().to_string();
    let key2 = path.to_string_lossy().to_string();
    let m = STEAM_INDEX.get_or_init(|| Mutex::new(None));
    let mut guard = m.lock().unwrap_or_else(|e| e.into_inner());
    let idx = guard.get_or_insert_with(build_steam_index);
    if let Some(v) = idx.get(&key) {
        return Some(v.clone());
    }
    // also check parent (sometimes disc is inside installdir)
    idx.get(&key2).cloned()
}

fn find_heroic_install(path: &Path) -> Option<HeroicInstall> {
    let canon = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let key = canon.to_string_lossy().to_string();
    let key2 = path.to_string_lossy().to_string();
    let m = HEROIC_INDEX.get_or_init(|| Mutex::new(None));
    let mut guard = m.lock().unwrap_or_else(|e| e.into_inner());
    let idx = guard.get_or_insert_with(build_heroic_index);
    idx.get(&key).cloned().or_else(|| idx.get(&key2).cloned())
}

fn detect_launch(path: &Path, is_dir: bool) -> Option<LaunchAction> {
    if !is_dir {
        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_lowercase();
        if matches!(ext.as_str(), "desktop") {
            return Some(LaunchAction {
                kind: "desktop".into(),
                target: path.to_string_lossy().to_string(),
                label: "Run".into(),
            });
        }
        if matches!(ext.as_str(), "appimage" | "x86_64" | "exe" | "sh") {
            return Some(LaunchAction {
                kind: "exec".into(),
                target: path.to_string_lossy().to_string(),
                label: "Run".into(),
            });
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
    if let Some(action) = find_heroic_install(path).and_then(|h| h.launch_action()) {
        return Some(action);
    }
    let (best, plat, _) = find_executables_in(path, 3, true).into_iter().next()?;
    let kind = if plat == "desktop" {
        "desktop"
    } else if plat == "windows" {
        "file"
    } else {
        "exec"
    };
    Some(LaunchAction {
        kind: kind.into(),
        target: best.to_string_lossy().to_string(),
        label: "Run".into(),
    })
}

fn norm_title(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_alphanumeric())
        .collect::<String>()
        .to_lowercase()
}

fn clean_name(raw: &str) -> String {
    let mut s = raw.replace(['_', '.', '-'], " ");
    s = s.split_whitespace().collect::<Vec<_>>().join(" ");
    s.trim().to_string()
}

fn sgdb_query_name(
    is_dir: bool,
    base_name: &str,
    steam: Option<&SteamInstall>,
    heroic: Option<&HeroicInstall>,
) -> String {
    let raw = steam
        .map(|s| s.name.as_str())
        .or_else(|| heroic.map(|h| h.title.as_str()));
    match raw {
        Some(name) => clean_name(name),
        None if is_dir => clean_name(base_name),
        None => clean_name(&rom_title(base_name)),
    }
}

fn sgdb_cache_key(query: &str, steam_appid: Option<&str>) -> String {
    if let Some(id) = steam_appid {
        return format!("steam:{id}");
    }
    format!("name:{}", query.to_lowercase())
}

pub fn sgdb_api_key() -> String {
    state::get_or("sgdbApiKey", "")
}

/// What the last check said about the key, for the start of the next session.
pub fn saved_key_status() -> &'static str {
    match state::get_or("sgdbKeyOk", "").as_str() {
        _ if sgdb_api_key().is_empty() => "",
        "true" => "ok",
        "false" => "bad",
        _ => "offline",
    }
}

/// Being offline says nothing about the key, so that keeps the last answer.
pub fn save_key_status(status: &str) {
    match status {
        "ok" => {
            state::set("sgdbKeyOk", "true");
            // Lookups that failed with an old key are tried again.
            let mut g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
            let before = g.by_key.len();
            g.by_key.retain(|_, e| !e.miss);
            if g.by_key.len() != before {
                save_sgdb_cache(&g);
            }
        }
        "bad" => state::set("sgdbKeyOk", "false"),
        "" => state::set("sgdbKeyOk", ""),
        _ => {}
    }
}

/// "ok", "bad" or "offline" (no answer from SteamGridDB).
pub fn check_key(key: &str) -> &'static str {
    let mut cmd = std::process::Command::new("curl");
    cmd.args([
        "-sSL",
        "--max-time",
        "15",
        "-A",
        SGDB_AGENT,
        "-H",
        "@-",
        "-o",
        "/dev/null",
        "-w",
        "%{http_code}",
        "https://www.steamgriddb.com/api/v2/search/autocomplete/portal",
    ]);
    let (_, code, _) = util::run_capture(cmd, Some(auth_header(key).as_bytes()));
    key_status(code.trim())
}

fn key_status(http_code: &str) -> &'static str {
    match http_code {
        "200" => "ok",
        "401" | "403" => "bad",
        _ => "offline",
    }
}

/// Read by curl from its input: arguments are visible to every process.
fn auth_header(key: &str) -> String {
    format!("Authorization: Bearer {key}\n")
}

fn fetch_sgdb_cover(query: &str, steam_appid: Option<&str>) -> Option<SgdbCacheEntry> {
    let key = sgdb_api_key();
    if key.is_empty() {
        return None;
    }
    let now = now_secs();
    let cache_key = sgdb_cache_key(query, steam_appid);
    {
        let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(e) = g.by_key.get(&cache_key) {
            if sgdb_entry_usable(e, now) {
                return Some(e.clone());
            }
        }
    }

    let result = (|| -> Option<SgdbCacheEntry> {
        let (game_id, title) = if let Some(appid) = steam_appid {
            let url = format!("https://www.steamgriddb.com/api/v2/games/steam/{appid}");
            let body = curl_get_json(&url, &key)?;
            let data = body.get("data")?;
            let id = data.get("id")?.as_i64()?.to_string();
            let name = data
                .get("name")
                .and_then(|x| x.as_str())
                .unwrap_or(query)
                .to_string();
            (id, name)
        } else {
            let url = format!(
                "https://www.steamgriddb.com/api/v2/search/autocomplete/{}",
                url_encode(query)
            );
            let body = curl_get_json(&url, &key)?;
            let arr = body.get("data")?.as_array()?;
            // Name search is only trusted on a normalized exact title match;
            // a wrong cover is worse than the icon fallback.
            let want = norm_title(query);
            let hit = arr.iter().find(|g| {
                g.get("name")
                    .and_then(|x| x.as_str())
                    .map(|n| norm_title(n) == want)
                    .unwrap_or(false)
            })?;
            let id = hit.get("id")?.as_i64()?.to_string();
            let name = hit
                .get("name")
                .and_then(|x| x.as_str())
                .unwrap_or(query)
                .to_string();
            (id, name)
        };

        let grid_url = format!("https://www.steamgriddb.com/api/v2/grids/game/{game_id}?dimensions=600x900,660x930,512x512&types=static");
        let body = curl_get_json(&grid_url, &key)?;
        let arr = body.get("data")?.as_array()?;
        let first = arr.first()?;
        let img_url = first.get("url").and_then(|x| x.as_str())?;
        let cover = download_to_cache(img_url, &cache_key)?;
        Some(SgdbCacheEntry {
            title: Some(title),
            cover: Some(cover),
            fetched_at: now,
            miss: false,
        })
    })();

    let entry = result.unwrap_or(SgdbCacheEntry {
        title: None,
        cover: None,
        fetched_at: now,
        miss: true,
    });
    let mut g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
    g.by_key.insert(cache_key, entry.clone());
    save_sgdb_cache(&g);
    Some(entry)
}

fn curl_get_json(url: &str, key: &str) -> Option<serde_json::Value> {
    let mut cmd = std::process::Command::new("curl");
    cmd.args(["-fsSL", "-A", SGDB_AGENT, "-H", "@-", url]);
    let (ok, body, _) = util::run_capture(cmd, Some(auth_header(key).as_bytes()));
    if !ok {
        return None;
    }
    serde_json::from_str(&body).ok()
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
    if dest.is_file() {
        return Some(dest.to_string_lossy().to_string());
    }
    let status = std::process::Command::new("curl")
        .args(["-fsSL", "-A", SGDB_AGENT, "-o"])
        .arg(&dest)
        .arg(url)
        .status()
        .ok()?;
    if !status.success() {
        let _ = fs::remove_file(&dest);
        return None;
    }
    Some(dest.to_string_lossy().to_string())
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            b' ' => out.push_str("%20"),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn enrich_disc(path: &Path, is_dir: bool, base_name: &str) -> (String, String, String) {
    // returns (display_name, cover_path, source). Cache-only; network refresh is separate.
    let steam = if is_dir {
        find_steam_install(path)
    } else {
        None
    };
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
        .or_else(|| heroic.as_ref().map(|h| h.title.clone()))
        .unwrap_or_else(|| base_name.to_string());
    let mut cover = String::new();

    let appid = steam.as_ref().map(|s| s.appid.as_str());
    let query = sgdb_query_name(is_dir, base_name, steam.as_ref(), heroic.as_ref());
    let cache_key = sgdb_cache_key(&query, appid);
    let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(e) = g.by_key.get(&cache_key) {
        if now_secs().saturating_sub(e.fetched_at) < SGDB_TTL_SECS {
            if let Some(t) = &e.title {
                if !t.is_empty() {
                    display = t.clone();
                }
            }
            if let Some(c) = &e.cover {
                if Path::new(c).is_file() {
                    cover = c.clone();
                }
            }
        }
    }
    (display, cover, source.to_string())
}

fn refresh_disc_sgdb(path: &Path, is_dir: bool, base_name: &str) -> bool {
    let steam = if is_dir {
        find_steam_install(path)
    } else {
        None
    };
    let heroic = if steam.is_none() && is_dir {
        find_heroic_install(path)
    } else {
        None
    };
    let appid = steam.as_ref().map(|s| s.appid.as_str());
    let query = sgdb_query_name(is_dir, base_name, steam.as_ref(), heroic.as_ref());
    let cache_key = sgdb_cache_key(&query, appid);
    let needs = {
        let g = sgdb_cache().lock().unwrap_or_else(|e| e.into_inner());
        match g.by_key.get(&cache_key) {
            Some(e) => !sgdb_entry_usable(e, now_secs()),
            None => true,
        }
    };
    if !needs {
        return false;
    }
    fetch_sgdb_cover(&query, appid).is_some()
}

pub fn refresh_bookshelf_metadata(dir: &Path) {
    if crate::network::is_remote_path(dir) || sgdb_api_key().is_empty() {
        return;
    }
    let data = build_bookshelf_paths(dir);
    // A ROM set can hold thousands: fetch some each visit, not all at once.
    let mut fetches = 0;
    for (path, is_dir, base_name) in data {
        if refresh_disc_sgdb(&path, is_dir, &base_name) {
            fetches += 1;
            if fetches >= 200 {
                break;
            }
        }
    }
}

fn build_bookshelf_paths(dir: &Path) -> Vec<(PathBuf, bool, String)> {
    build_bookshelf(dir)
        .shelves
        .into_iter()
        .flat_map(|sh| sh.items.into_iter())
        .map(|i| (PathBuf::from(&i.path), i.is_dir, i.name))
        .collect()
}

const SKIP_DIRS: &[&str] = &[
    "lib",
    "lib32",
    "lib64",
    "libs",
    "_commonredist",
    "commonredist",
    "redist",
    "redistributables",
    "__macosx",
    "jre",
    "java",
    "mono",
    "dotnet",
    "directx",
    "vcredist",
    "engine",
    "plugins",
    "steamworks shared",
    "__installer",
    "_installer",
    "installers",
    "support",
];
const SKIP_EXEC_WORDS: &[&str] = &[
    "crash",
    "unins",
    "redist",
    "setup",
    "dxsetup",
    "install",
    "report",
    "helper",
    "updater",
    "cefprocess",
    "subprocess",
    "webhelper",
    "diagnostic",
    "benchmark",
];
const BIN_DIRS: &[&str] = &[
    "bin",
    "bin32",
    "bin64",
    "x64",
    "x86",
    "x86_64",
    "amd64",
    "binaries",
    "linux",
    "linux64",
    "linux_x64",
    "win64",
    "win32",
    "windows",
    "game",
    "app",
    "build",
    "release",
    "shipping",
];
const STEAM_TOOL_PREFIXES: &[&str] = &[
    "proton",
    "steam linux runtime",
    "steamworks shared",
    "steamlinuxruntime",
];

fn sorted_children(dir: &Path) -> Vec<PathBuf> {
    let Ok(rd) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut v: Vec<PathBuf> = rd
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            !p.file_name()
                .and_then(|n| n.to_str())
                .unwrap_or(".")
                .starts_with('.')
        })
        .collect();
    v.sort_by_key(|p| {
        p.file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .to_lowercase()
    });
    v
}

fn is_elf(p: &Path) -> bool {
    use std::io::Read;
    let mut buf = [0u8; 4];
    fs::File::open(p)
        .and_then(|mut f| f.read_exact(&mut buf))
        .is_ok()
        && buf == *b"\x7fELF"
}

fn exec_platform(p: &Path) -> Option<&'static str> {
    let name = p
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_lowercase();
    if SKIP_EXEC_WORDS.iter().any(|w| name.contains(w)) || name.contains(".so") {
        return None;
    }
    let ext = p
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_lowercase();
    match ext.as_str() {
        "desktop" => return Some("desktop"),
        "appimage" => return Some("linux"),
        "exe" => return Some("windows"),
        "dll" | "pak" | "dat" | "json" | "txt" | "png" | "jpg" | "ini" | "cfg" | "pck" | "bin"
        | "py" => return None,
        _ => {}
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let exec_bit = p
            .metadata()
            .map(|m| m.permissions().mode() & 0o111 != 0)
            .unwrap_or(false);
        if !exec_bit {
            return None;
        }
        if ext == "sh" {
            return Some("script");
        }
        if is_elf(p) {
            return Some("linux");
        }
        if ext == "x86_64" || ext == "x86" {
            return Some("linux");
        }
    }
    None
}

/// Launchable files under `root`, best guess first.
fn find_executables(root: &Path, max_depth: usize) -> Vec<(PathBuf, &'static str, usize)> {
    find_executables_in(root, max_depth, false)
}

/// `bin_only` descends only through bin-style folders, so a folder of games
/// is not mistaken for a game itself.
fn find_executables_in(
    root: &Path,
    max_depth: usize,
    bin_only: bool,
) -> Vec<(PathBuf, &'static str, usize)> {
    let mut out = Vec::new();
    let mut stack = vec![(root.to_path_buf(), 0usize)];
    let mut seen = 0usize;
    while let Some((dir, depth)) = stack.pop() {
        for p in sorted_children(&dir) {
            seen += 1;
            if seen > 4000 {
                break;
            }
            if p.is_dir() {
                let n = p
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("")
                    .to_lowercase();
                let allowed = if bin_only {
                    BIN_DIRS.contains(&n.as_str())
                } else {
                    !SKIP_DIRS.contains(&n.as_str()) && !n.ends_with("_data")
                };
                if depth < max_depth && allowed {
                    stack.push((p, depth + 1));
                }
            } else if let Some(plat) = exec_platform(&p) {
                out.push((p, plat, depth));
            }
        }
    }
    let root_name = clean_name(root.file_name().and_then(|n| n.to_str()).unwrap_or(""))
        .to_lowercase()
        .replace(' ', "");
    let score = |p: &Path, plat: &str, depth: usize| -> i64 {
        let stem = clean_name(p.file_stem().and_then(|n| n.to_str()).unwrap_or(""))
            .to_lowercase()
            .replace(' ', "");
        let mut s = 0i64;
        if !root_name.is_empty() && (stem.contains(&root_name) || root_name.contains(&stem)) {
            s += 40;
        }
        s -= depth as i64 * 10;
        s += match plat {
            "desktop" => 25,
            "linux" => 20,
            "script" => 10,
            "windows" => 5,
            _ => 0,
        };
        if stem.contains("launcher") || stem.starts_with("start") || stem.starts_with("run") {
            s += 8;
        }
        s += (p.metadata().map(|m| m.len()).unwrap_or(0) / (8 * 1024 * 1024)).min(15) as i64;
        s
    };
    out.sort_by_key(|(p, plat, d)| -score(p, plat, *d));
    out
}

fn steam_common(dir: &Path) -> Option<PathBuf> {
    let c = dir.join("steamapps").join("common");
    if c.is_dir() {
        return Some(c);
    }
    let n = dir
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_lowercase();
    if n == "steamapps" && dir.join("common").is_dir() {
        return Some(dir.join("common"));
    }
    if n == "common"
        && dir
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
            .map(|n| n.eq_ignore_ascii_case("steamapps"))
            .unwrap_or(false)
    {
        return Some(dir.to_path_buf());
    }
    None
}

fn steam_games_in(common: &Path) -> Vec<DiscItem> {
    sorted_children(common)
        .into_iter()
        .filter(|p| p.is_dir())
        .filter(|p| {
            let n = p
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("")
                .to_lowercase();
            !STEAM_TOOL_PREFIXES.iter().any(|t| n.starts_with(t))
        })
        .map(|p| {
            let mut d = make_disc(&p, true);
            if d.source == "file" {
                d.subtitle = "Steam".into();
                d.source = "steam".into();
            }
            d
        })
        .collect()
}

/// A folder is a game when Steam/Heroic know it or it holds a launchable file.
pub fn is_game_dir(dir: &Path) -> bool {
    if crate::network::is_remote_path(dir) || !dir.is_dir() || steam_common(dir).is_some() {
        return false;
    }
    find_steam_install(dir).is_some()
        || find_heroic_install(dir).is_some()
        || !find_executables_in(dir, 3, true).is_empty()
}

/// A game folder the user is browsing: Steam/Heroic know it, or it holds a
/// launchable file and sits under a games-like folder or Steam library.
pub fn is_game_location(dir: &Path) -> bool {
    if crate::network::is_remote_path(dir) || !dir.is_dir() || steam_common(dir).is_some() {
        return false;
    }
    if find_steam_install(dir).is_some() || find_heroic_install(dir).is_some() {
        return true;
    }
    let under_games = dir.ancestors().skip(1).take(4).any(|a| {
        offers_bookshelf(a)
            || a.file_name()
                .and_then(|n| n.to_str())
                .map(|n| n.eq_ignore_ascii_case("common"))
                .unwrap_or(false)
    });
    under_games && !find_executables_in(dir, 3, true).is_empty()
}

pub fn game_info(dir: &Path) -> GameInfo {
    let is_game = is_game_location(dir);
    if !is_game {
        return GameInfo {
            is_game,
            title: String::new(),
            cover: String::new(),
            source: "file".into(),
            execs: Vec::new(),
        };
    }

    let base = dir
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("")
        .to_string();
    let (title, cover, source) = enrich_disc(dir, true, &base);
    let mut execs = Vec::new();
    let install_launch = if let Some(inst) = find_steam_install(dir) {
        Some(LaunchAction {
            kind: "steam".into(),
            target: format!("steam://rungameid/{}", inst.appid),
            label: "Play".into(),
        })
    } else {
        find_heroic_install(dir).and_then(|h| h.launch_action())
    };
    if let Some(l) = install_launch.as_ref() {
        execs.push(GameExec {
            name: title.clone(),
            path: dir.to_string_lossy().to_string(),
            rel: if l.kind == "steam" {
                "Steam".into()
            } else {
                "Heroic".into()
            },
            platform: l.kind.clone(),
            size: 0,
            launch: l.clone(),
        });
    }
    let executable_candidates = find_executables(dir, 3);
    for (p, plat, _) in executable_candidates.into_iter().take(24) {
        let kind = if plat == "desktop" {
            "desktop"
        } else if plat == "windows" {
            "file"
        } else {
            "exec"
        };
        let rel = p
            .strip_prefix(dir)
            .map(|r| r.to_string_lossy().to_string())
            .unwrap_or_default();
        execs.push(GameExec {
            name: p
                .file_stem()
                .and_then(|n| n.to_str())
                .unwrap_or("")
                .to_string(),
            path: p.to_string_lossy().to_string(),
            rel,
            platform: plat.to_string(),
            size: p.metadata().map(|m| m.len()).unwrap_or(0),
            launch: LaunchAction {
                kind: kind.into(),
                target: p.to_string_lossy().to_string(),
                label: "Run".into(),
            },
        });
    }
    GameInfo {
        is_game,
        title,
        cover,
        source,
        execs,
    }
}

pub fn game_info_json(dir: &str) -> String {
    serde_json::to_string(&game_info(Path::new(dir))).unwrap_or_else(|_| "{}".into())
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
        format!(
            "{}-{}",
            crate::pane::hex_path(&path.to_string_lossy()),
            modified
        )
    } else {
        String::new()
    };
    let launch = detect_launch(path, is_dir);
    let (display_name, cover, source) = enrich_disc(path, is_dir, &base_name);
    let subtitle = match source.as_str() {
        "steam" => "Steam".to_string(),
        "heroic" => "Heroic".to_string(),
        _ => {
            if is_dir && launch.is_some() {
                "Game".to_string()
            } else if is_dir {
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
    if crate::network::is_remote_path(dir) {
        return BookshelfData {
            shelves: Vec::new(),
            shelved: Vec::new(),
        };
    }

    let mut shelves: Vec<Shelf> = Vec::new();
    let mut library: Vec<DiscItem> = Vec::new();
    let mut shelved: Vec<String> = Vec::new();

    if let Some(common) = steam_common(dir) {
        library.extend(steam_games_in(&common));
        if let Ok(rel) = common.strip_prefix(dir) {
            if let Some(first) = rel.components().next() {
                shelved.push(dir.join(first).to_string_lossy().to_string());
            }
        }
    }

    for rom in roms_in(dir) {
        shelved.push(rom.path.clone());
        library.push(rom);
    }

    for p in sorted_children(dir) {
        if !p.is_dir() {
            continue;
        }
        let key = p.to_string_lossy().to_string();
        if shelved.contains(&key) {
            continue;
        }
        let name = p
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_string();
        if is_game_dir(&p) {
            library.push(make_disc(&p, true));
            shelved.push(key);
            continue;
        }
        // "Emulation/roms" keeps a folder per console, so each gets a shelf.
        if name_words(&folder_name(&p)).contains(&"roms") {
            let before = shelves.len();
            for console in sorted_children(&p).into_iter().filter(|c| c.is_dir()) {
                let items = roms_in(&console);
                if !items.is_empty() {
                    shelves.push(Shelf {
                        name: console
                            .file_name()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .to_string(),
                        path: console.to_string_lossy().to_string(),
                        items,
                    });
                }
            }
            let loose = roms_in(&p);
            if loose.is_empty() && shelves.len() > before {
                shelved.push(key);
                continue;
            }
        }
        let mut games: Vec<DiscItem> = match steam_common(&p) {
            Some(common) => steam_games_in(&common),
            None => sorted_children(&p)
                .into_iter()
                .filter(|c| is_game_dir(c))
                .map(|c| make_disc(&c, true))
                .collect(),
        };
        games.extend(roms_in(&p));
        if !games.is_empty() {
            shelves.push(Shelf {
                name,
                path: key.clone(),
                items: games,
            });
            shelved.push(key);
        }
    }

    if !library.is_empty() {
        shelves.insert(
            0,
            Shelf {
                name: String::new(),
                path: dir.to_string_lossy().to_string(),
                items: library,
            },
        );
    }
    BookshelfData { shelves, shelved }
}

pub fn bookshelf_json(dir: &str) -> String {
    let p = PathBuf::from(dir);
    if !p.is_dir() {
        return "{\"shelves\":[],\"shelved\":[]}".to_string();
    }
    let data = build_bookshelf(&p);
    serde_json::to_string(&data).unwrap_or_else(|_| "{\"shelves\":[]}".to_string())
}

// ---- Recently played ----------------------------------------------------

const RECENT_LAUNCHES_KEY: &str = "recentGameLaunches";

#[derive(Clone, Debug, Serialize)]
pub struct RecentGame {
    #[serde(flatten)]
    pub disc: DiscItem,
    pub last_played: u64,
}

fn steam_roots() -> Vec<PathBuf> {
    let home = util::home();
    let mut v: Vec<PathBuf> = [
        home.join(".steam/steam"),
        home.join(".local/share/Steam"),
        home.join(".var/app/com.valvesoftware.Steam/.local/share/Steam"),
        home.join("snap/steam/common/.local/share/Steam"),
    ]
    .into_iter()
    .filter(|p| p.is_dir())
    .map(|p| p.canonicalize().unwrap_or(p))
    .collect();
    v.sort();
    v.dedup();
    v
}

/// appid -> LastPlayed from every Steam user's localconfig.vdf.
fn steam_last_played() -> HashMap<String, u64> {
    let mut out: HashMap<String, u64> = HashMap::new();
    for root in steam_roots() {
        let Ok(users) = fs::read_dir(root.join("userdata")) else {
            continue;
        };
        for u in users.flatten() {
            let Ok(text) = fs::read_to_string(u.path().join("config/localconfig.vdf")) else {
                continue;
            };
            let mut stack: Vec<String> = Vec::new();
            let mut pending: Option<String> = None;
            let mut chars = text.chars().peekable();
            while let Some(c) = chars.next() {
                match c {
                    '"' => {
                        let mut s = String::new();
                        while let Some(ch) = chars.next() {
                            if ch == '\\' {
                                if let Some(n) = chars.next() {
                                    s.push(n);
                                }
                            } else if ch == '"' {
                                break;
                            } else {
                                s.push(ch);
                            }
                        }
                        match pending.take() {
                            None => pending = Some(s),
                            Some(k) => {
                                let n = stack.len();
                                if k.eq_ignore_ascii_case("LastPlayed")
                                    && n >= 2
                                    && stack[n - 2].eq_ignore_ascii_case("apps")
                                {
                                    if let Ok(ts) = s.parse::<u64>() {
                                        let e = out.entry(stack[n - 1].clone()).or_insert(0);
                                        *e = (*e).max(ts);
                                    }
                                }
                            }
                        }
                    }
                    '{' => stack.push(pending.take().unwrap_or_default()),
                    '}' => {
                        stack.pop();
                        pending = None;
                    }
                    _ => {}
                }
            }
        }
    }
    out
}

/// "2024-05-01T12:34:56.789Z" -> unix seconds (UTC; offsets ignored).
fn iso_to_epoch(s: &str) -> Option<u64> {
    let d = s.get(0..10)?;
    let mut it = d.split('-');
    let y: i64 = it.next()?.parse().ok()?;
    let m: i64 = it.next()?.parse().ok()?;
    let day: i64 = it.next()?.parse().ok()?;
    let t = s.get(11..19).unwrap_or("00:00:00");
    let mut tt = t.split(':');
    let hh: i64 = tt.next()?.parse().ok()?;
    let mm: i64 = tt.next()?.parse().ok()?;
    let ss: i64 = tt.next()?.parse().ok()?;
    let y2 = if m <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    let secs = days * 86400 + hh * 3600 + mm * 60 + ss;
    (secs > 0).then_some(secs as u64)
}

/// Heroic appName -> lastPlayed.
fn heroic_last_played() -> HashMap<String, u64> {
    let mut out = HashMap::new();
    let home = util::home();
    for root in [
        home.join(".config/heroic"),
        home.join(".var/app/com.heroicgameslauncher.hgl/config/heroic"),
    ] {
        let Ok(s) = fs::read_to_string(root.join("store/timestamp.json")) else {
            continue;
        };
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&s) else {
            continue;
        };
        let Some(obj) = v.as_object() else { continue };
        for (app, e) in obj {
            let ts = match e.get("lastPlayed") {
                Some(serde_json::Value::String(x)) => iso_to_epoch(x),
                Some(serde_json::Value::Number(n)) => {
                    n.as_u64()
                        .map(|v| if v > 10_000_000_000 { v / 1000 } else { v })
                }
                _ => None,
            };
            if let Some(ts) = ts {
                out.insert(app.clone(), ts);
            }
        }
    }
    out
}

fn loaf_launches() -> HashMap<String, u64> {
    state::get(RECENT_LAUNCHES_KEY)
        .and_then(|s| serde_json::from_str::<HashMap<String, u64>>(&s).ok())
        .unwrap_or_default()
}

/// Remembers a launch started from Loaf, keyed by the game folder.
pub fn record_launch(kind: &str, target: &str) {
    let dir = match kind {
        "steam" => {
            let appid = target.rsplit('/').next().unwrap_or("");
            steam_index()
                .into_iter()
                .find(|(_, v)| v.appid == appid)
                .map(|(k, _)| PathBuf::from(k))
        }
        "heroic" => {
            let app = target.rsplit('/').next().unwrap_or("");
            heroic_index()
                .into_iter()
                .find(|(_, v)| v.app_name == app)
                .map(|(k, _)| PathBuf::from(k))
        }
        _ => Path::new(target)
            .ancestors()
            .skip(1)
            .take(5)
            .find(|a| is_game_dir(a))
            .map(|a| a.to_path_buf()),
    };
    let Some(dir) = dir else { return };
    let mut map = loaf_launches();
    map.insert(dir.to_string_lossy().to_string(), now_secs());
    let mut v: Vec<(String, u64)> = map.into_iter().collect();
    v.sort_by_key(|x| std::cmp::Reverse(x.1));
    v.truncate(50);
    let map: HashMap<String, u64> = v.into_iter().collect();
    state::set(
        RECENT_LAUNCHES_KEY,
        &serde_json::to_string(&map).unwrap_or_default(),
    );
}

fn recent_game_paths(limit: usize) -> Vec<(String, u64)> {
    let mut by_path: HashMap<String, u64> = HashMap::new();
    let mut bump = |p: String, ts: u64| {
        let e = by_path.entry(p).or_insert(0);
        *e = (*e).max(ts);
    };
    let steam_lp = steam_last_played();
    for (path, inst) in steam_index() {
        if let Some(ts) = steam_lp.get(&inst.appid) {
            bump(path, *ts);
        }
    }
    let heroic_lp = heroic_last_played();
    for (path, inst) in heroic_index() {
        if let Some(ts) = heroic_lp.get(&inst.app_name) {
            bump(path, *ts);
        }
    }
    for (path, ts) in loaf_launches() {
        bump(path, ts);
    }
    let mut v: Vec<(String, u64)> = by_path
        .into_iter()
        .filter(|(p, ts)| *ts > 0 && Path::new(p).is_dir())
        .collect();
    v.sort_by_key(|x| std::cmp::Reverse(x.1));
    v.truncate(limit);
    v
}

pub fn recent_games(limit: usize) -> Vec<RecentGame> {
    recent_game_paths(limit)
        .into_iter()
        .map(|(p, ts)| RecentGame {
            disc: make_disc(Path::new(&p), true),
            last_played: ts,
        })
        .collect()
}

pub fn refresh_recent_games_metadata(limit: usize) -> bool {
    if sgdb_api_key().is_empty() {
        return false;
    }
    let mut changed = false;
    for (p, _) in recent_game_paths(limit) {
        let path = Path::new(&p);
        let base_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("")
            .to_string();
        if refresh_disc_sgdb(path, true, &base_name) {
            changed = true;
        }
    }
    changed
}

pub fn recent_games_json(limit: usize) -> String {
    serde_json::to_string(&recent_games(limit)).unwrap_or_else(|_| "[]".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn heroic_games_launch_through_their_store() {
        let base = std::env::temp_dir().join(format!("loaf-heroic-{}", std::process::id()));
        let write = |file: &str, body: &str| {
            let p = base.join(file);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, body).unwrap();
        };
        write(
            "legendaryConfig/legendary/installed.json",
            r#"{"Quail":{"title":"Epic Game","install_path":"/g/epic","is_dlc":false},
                "Addon":{"title":"Addon","install_path":"/g/epic","is_dlc":true}}"#,
        );
        write(
            "store_cache/gog_library.json",
            r#"{"games":[{"app_name":"1207","title":"Gog Game","install":{}},
                {"app_name":"9","title":"Removed","install":{"install_path":"/g/removed"}}]}"#,
        );
        write(
            "gog_store/installed.json",
            r#"{"installed":[{"appName":"1207","install_path":"/g/gog"},
                {"appName":"1208","install_path":"/g/gog","is_dlc":true}]}"#,
        );
        write(
            "nile_config/nile/installed.json",
            r#"[{"id":"amzn","path":"/g/Amazon Game"}]"#,
        );

        let mut idx = HeroicIndex::new();
        read_heroic_installs(&base, &mut idx);
        let _ = fs::remove_dir_all(&base);

        let found = |p: &str| {
            let h = &idx[p];
            (h.title.clone(), h.launch_action().unwrap().target)
        };
        assert_eq!(idx.len(), 3);
        assert_eq!(
            found("/g/epic"),
            ("Epic Game".into(), "heroic://launch/legendary/Quail".into())
        );
        assert_eq!(
            found("/g/gog"),
            ("Gog Game".into(), "heroic://launch/gog/1207".into())
        );
        assert_eq!(
            found("/g/Amazon Game"),
            ("Amazon Game".into(), "heroic://launch/nile/amzn".into())
        );
    }

    #[test]
    fn key_answers() {
        assert_eq!(key_status("200"), "ok");
        assert_eq!(key_status("401"), "bad");
        assert_eq!(key_status("000"), "offline");
        assert_eq!(key_status("503"), "offline");
    }

    #[test]
    fn roms_go_on_shelves_per_console() {
        let base = std::env::temp_dir().join(format!("loaf-shelves-{}", std::process::id()));
        let snes = base.join("Emulation/roms/snes");
        let ps1 = base.join("Emulation/roms/ps1");
        for d in [&snes, &ps1, &base.join("Backups")] {
            fs::create_dir_all(d).unwrap();
        }
        for f in [
            snes.join("Super_Game (USA) [!].sfc"),
            snes.join("notes.txt"),
            ps1.join("Racer.cue"),
            ps1.join("Racer.bin"),
            base.join("Backups/linux.iso"),
            base.join("Backups/pocket.gba"),
        ] {
            fs::write(f, "x").unwrap();
        }

        let shelves = build_bookshelf(&base.join("Emulation")).shelves;
        let names: Vec<_> = shelves.iter().map(|s| s.name.as_str()).collect();
        assert_eq!(names, ["ps1", "snes"]);
        assert_eq!(shelves[0].items.len(), 1);
        assert_eq!(shelves[1].items.len(), 1);
        assert_eq!(shelves[1].items[0].display_name, "Super Game");
        assert_eq!(shelves[1].items[0].launch.as_ref().unwrap().kind, "file");

        // Inside a console folder its ROMs are the library itself.
        assert_eq!(build_bookshelf(&snes).shelves[0].items.len(), 1);
        // A disc image only counts as a game inside a ROM folder.
        assert_eq!(
            build_bookshelf(&base.join("Backups")).shelves[0]
                .items
                .len(),
            1
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn bookshelf_only_in_game_folders() {
        for yes in [
            "/home/u/Games",
            "/home/u/game",
            "/mnt/ssd/GAMES",
            "/home/u/PC Games",
            "/home/u/old-games",
            "/home/u/Oyunlar",
            "/home/u/VideoGames",
            "/home/u/Library",
            "/home/u/Steam Library",
            "/home/u/.local/share/Steam",
            "/home/u/ROMs (USA)",
            "/home/u/roms/switch",
            "/home/u/Emulation",
            "/home/u/RetroArch",
            "/home/u/Nintendo 64",
            "/home/u/PS2",
        ] {
            assert!(offers_bookshelf(Path::new(yes)), "{yes}");
        }
        for no in [
            "/",
            "/home/u",
            "/home/u/Pictures",
            "/home/u/Games/Celeste",
            "/home/u/Game of Thrones",
            "/home/u/Endgame",
            "/home/u/Photo Library",
            "/home/u/CD-ROM",
            "/home/u/switch",
            "/mnt/ssd/steamapps/common/Steam World",
        ] {
            assert!(!offers_bookshelf(Path::new(no)), "{no}");
        }
    }

    #[test]
    fn bookshelf_is_the_default_only_in_the_home_games_folder() {
        let home = Path::new("/home/u");
        assert!(is_home_games(Path::new("/home/u/Games"), home));
        assert!(is_home_games(Path::new("/home/u/game"), home));
        assert!(!is_home_games(Path::new("/mnt/ssd/Games"), home));
        assert!(!is_home_games(Path::new("/home/u/Documents/Games"), home));
        assert!(!is_home_games(Path::new("/home/u/Library"), home));
        assert!(!is_home_games(home, home));
    }

    #[test]
    fn sgdb_cache_key_matches_query_for_roms_and_launchers() {
        let rom_q = sgdb_query_name(false, "Super_Mario_World (USA) [!].sfc", None, None);
        assert_eq!(rom_q, "Super Mario World");
        assert_eq!(sgdb_cache_key(&rom_q, None), "name:super mario world");

        let heroic = HeroicInstall {
            title: "Cyberpunk 2077".to_string(),
            app_name: "cyberpunk".to_string(),
            runner: "gog".to_string(),
        };
        let heroic_q = sgdb_query_name(true, "Cyberpunk2077", None, Some(&heroic));
        assert_eq!(heroic_q, "Cyberpunk 2077");
        assert_eq!(sgdb_cache_key(&heroic_q, None), "name:cyberpunk 2077");

        let steam = SteamInstall {
            appid: "620".to_string(),
            name: "Portal 2".to_string(),
            installdir: "Portal 2".to_string(),
        };
        let steam_q = sgdb_query_name(true, "Portal 2", Some(&steam), None);
        assert_eq!(sgdb_cache_key(&steam_q, Some("620")), "steam:620");
    }

    #[test]
    fn sgdb_entry_with_missing_cover_file_is_not_usable() {
        let now = now_secs();
        let missing = std::env::temp_dir().join(format!("loaf-missing-{}.png", std::process::id()));
        let _ = fs::remove_file(&missing);
        let entry = SgdbCacheEntry {
            title: Some("Portal 2".to_string()),
            cover: Some(missing.to_string_lossy().to_string()),
            fetched_at: now,
            miss: false,
        };
        assert!(!sgdb_entry_usable(&entry, now));

        fs::write(&missing, b"png").unwrap();
        assert!(sgdb_entry_usable(&entry, now));
        let _ = fs::remove_file(&missing);
    }
}
