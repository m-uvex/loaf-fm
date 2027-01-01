//! Process-wide state shared by every Loaf object: persisted settings and
//! folder visit counts. Stored under `$XDG_CONFIG_HOME/loaf/`.

use crate::util::{self, lock};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex, OnceLock};

static SETTINGS: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);
static VISITS: Mutex<Option<HashMap<String, u32>>> = Mutex::new(None);

struct PendingWrites {
    settings_edits: HashMap<String, String>,
    settings_snapshot: Option<HashMap<String, String>>,
    visits: Option<HashMap<String, u32>>,
    busy: bool,
}

struct PersistWorker {
    state: Mutex<PendingWrites>,
    cond: Condvar,
}

static PERSIST_WORKER: OnceLock<Arc<PersistWorker>> = OnceLock::new();

fn persist_worker() -> &'static Arc<PersistWorker> {
    PERSIST_WORKER.get_or_init(|| {
        let worker = Arc::new(PersistWorker {
            state: Mutex::new(PendingWrites {
                settings_edits: HashMap::new(),
                settings_snapshot: None,
                visits: None,
                busy: false,
            }),
            cond: Condvar::new(),
        });
        let bg = Arc::clone(&worker);
        let _ = std::thread::Builder::new()
            .name("loaf-state-writer".into())
            .spawn(move || persist_loop(bg));
        worker
    })
}

fn merge_settings_snapshot(
    on_disk: HashMap<String, String>,
    fallback: HashMap<String, String>,
    edits: &HashMap<String, String>,
) -> HashMap<String, String> {
    let mut merged = if on_disk.is_empty() {
        fallback
    } else {
        on_disk
    };
    for (k, v) in edits {
        merged.insert(k.clone(), v.clone());
    }
    merged
}

fn persist_loop(worker: Arc<PersistWorker>) {
    loop {
        let (edits, snapshot, visits) = {
            let mut guard = lock(&worker.state);
            while guard.settings_edits.is_empty() && guard.visits.is_none() {
                guard = worker.cond.wait(guard).unwrap_or_else(|e| e.into_inner());
            }
            guard.busy = true;
            (
                std::mem::take(&mut guard.settings_edits),
                guard.settings_snapshot.take(),
                guard.visits.take(),
            )
        };

        if !edits.is_empty() {
            // Other windows are separate processes writing the same file, so their
            // changes are merged in. An admin window keeps its imported values.
            let on_disk = if imported_admin_snapshot().is_none() {
                read_settings_file()
            } else {
                HashMap::new()
            };
            let merged = merge_settings_snapshot(on_disk, snapshot.unwrap_or_default(), &edits);
            let mut sorted: Vec<(&String, &String)> = merged.iter().collect();
            sorted.sort();
            let obj: serde_json::Map<String, serde_json::Value> = sorted
                .into_iter()
                .map(|(k, v)| (k.clone(), serde_json::Value::String(v.clone())))
                .collect();
            let json = serde_json::to_string_pretty(&obj).unwrap_or_else(|_| "{}".into());
            if let Err(e) = util::write_atomic(&settings_file(), json.as_bytes()) {
                eprintln!("loaf: could not save settings: {}", e);
            }
        }

        if let Some(visits_map) = visits {
            let _ = util::write_atomic(
                &visits_file(),
                serde_json::to_string(&visits_map)
                    .unwrap_or_default()
                    .as_bytes(),
            );
        }

        let mut guard = lock(&worker.state);
        guard.busy = false;
        worker.cond.notify_all();
    }
}

/// Blocks until all queued settings and visit writes have finished on disk.
pub fn flush() {
    let Some(worker) = PERSIST_WORKER.get() else {
        return;
    };
    let mut guard = lock(&worker.state);
    while guard.busy || !guard.settings_edits.is_empty() || guard.visits.is_some() {
        guard = worker.cond.wait(guard).unwrap_or_else(|e| e.into_inner());
    }
}

fn config_dir() -> PathBuf {
    util::config_home().join("loaf")
}

fn settings_file() -> PathBuf {
    config_dir().join("config.json")
}

fn read_settings_file() -> HashMap<String, String> {
    let mut map = HashMap::new();
    if let Ok(content) = std::fs::read_to_string(settings_file()) {
        if let Ok(serde_json::Value::Object(obj)) =
            serde_json::from_str::<serde_json::Value>(&content)
        {
            for (k, v) in obj {
                let s = match v {
                    serde_json::Value::String(s) => s,
                    other => other.to_string(),
                };
                map.insert(k, s);
            }
        }
    }
    map
}

fn load_settings() -> HashMap<String, String> {
    let mut map = read_settings_file();
    if let Some(snapshot) = imported_admin_snapshot() {
        for (k, v) in &snapshot.settings {
            map.insert(k.clone(), v.clone());
        }
    }
    map
}

pub fn get(key: &str) -> Option<String> {
    let mut guard = lock(&SETTINGS);
    guard.get_or_insert_with(load_settings).get(key).cloned()
}

pub fn get_or(key: &str, default: &str) -> String {
    get(key)
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| default.to_string())
}

pub fn get_bool(key: &str, default: bool) -> bool {
    match get(key).as_deref() {
        Some("true") | Some("1") => true,
        Some("false") | Some("0") => false,
        _ => default,
    }
}

/// Stores a setting (written atomically in the background; unchanged values
/// are not rewritten).
pub fn set(key: &str, value: &str) {
    let snapshot = {
        let mut guard = lock(&SETTINGS);
        let map = guard.get_or_insert_with(load_settings);
        if map.get(key).map(|v| v == value).unwrap_or(false) {
            return;
        }
        map.insert(key.to_string(), value.to_string());
        map.clone()
    };
    let worker = persist_worker();
    let mut pending = lock(&worker.state);
    pending
        .settings_edits
        .insert(key.to_string(), value.to_string());
    pending.settings_snapshot = Some(snapshot);
    worker.cond.notify_one();
}

pub fn set_bool(key: &str, value: bool) {
    set(key, if value { "true" } else { "false" });
}

fn visits_file() -> PathBuf {
    config_dir().join("visits.json")
}

/// Counts a folder visit (for the "Frequent folders" row).
pub fn record_visit(path: &str) {
    let home = util::home().to_string_lossy().to_string();
    if path == home || path == "/" || !path.starts_with('/') {
        return;
    }
    let snapshot = {
        let mut guard = lock(&VISITS);
        let map = guard.get_or_insert_with(|| {
            std::fs::read_to_string(visits_file())
                .ok()
                .and_then(|s| serde_json::from_str(&s).ok())
                .unwrap_or_default()
        });
        *map.entry(path.to_string()).or_insert(0) += 1;
        // Keep the file small: forget the least visited folders.
        if map.len() > 200 {
            let mut v: Vec<(String, u32)> = map.iter().map(|(k, c)| (k.clone(), *c)).collect();
            v.sort_by_key(|entry| std::cmp::Reverse(entry.1));
            v.truncate(150);
            *map = v.into_iter().collect();
        }
        map.clone()
    };
    let worker = persist_worker();
    let mut pending = lock(&worker.state);
    pending.visits = Some(snapshot);
    worker.cond.notify_one();
}

/// Most visited folders that still exist, most visited first.
pub fn frequent(limit: usize) -> Vec<String> {
    let mut guard = lock(&VISITS);
    let map = guard.get_or_insert_with(|| {
        std::fs::read_to_string(visits_file())
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    });
    let mut v: Vec<(&String, &u32)> = map.iter().collect();
    v.sort_by(|a, b| b.1.cmp(a.1).then_with(|| a.0.cmp(b.0)));
    v.into_iter()
        .map(|(p, _)| p.clone())
        .filter(|p| std::path::Path::new(p).is_dir())
        .take(limit)
        .collect()
}

pub const ADMIN_SETTINGS_ENV: &str = "LOAF_ADMIN_SETTINGS";
pub const ADMIN_SNAPSHOT_VERSION: u32 = 1;
pub const ADMIN_SNAPSHOT_MAX_BYTES: usize = 64 * 1024;

/// Allowlisted settings keys safe to carry from the invoking user's Loaf window
/// into an elevated administrator window. Derived from QML `readSetting` and
/// Rust `state::get` readers; excludes session restore, visit history,
/// credentials, share/network secrets, custom commands, and update preferences.
pub const ADMIN_SETTINGS_ALLOWLIST: &[&str] = &[
    "themeMode",
    "systemDark",
    "accentName",
    "previousAccentName",
    "wallpaperPaletteSource",
    "backgroundOpacity",
    "panelOpacity",
    "cornerRadius",
    "density",
    "highContrast",
    "showOutlines",
    "outlineIntensity",
    "reduceMotion",
    "lowPower",
    "bookshelfArt",
    "fontChoice",
    "customFontFamily",
    "monoFontFamily",
    "fontScale",
    "fontWeight",
    "iconSource",
    "customIconTheme",
    "customIcons",
    "iconColor",
    "iconColorMode",
    "phosphorWeight",
    "systemIconTheme",
    "pcName",
    "pcSectionConfig",
    "pcSectionOrder",
    "sidebarCollapsedSections",
    "sidebarCustomTabs",
    "sidebarHiddenDrives",
    "sidebarShowInternalDrives",
    "sidebarTab",
    "hideTrashWhenEmpty",
    "pathBarMode",
    "showRefreshButton",
    "showPathBar",
    "showSearchBar",
    "notificationsButton",
    "topBarOrder",
    "showNewTabButton",
    "showRefreshButton",
    "showNewTabWindowButtons",
    "showNewWindowButton",
    "toolbarOperations",
    "showTooltips",
    "showThumbnails",
    "thumbnailShape",
    "showExtensions",
    "scrollStrength",
    "zoomIndex",
    "listColumnWidths",
    "listVisibleColumns",
    "view_mode",
    "sort_by",
    "sort_ascending",
    "group_by",
    "group_ascending",
    "folder_position",
    "show_hidden",
    "disambiguate_duplicates",
    "clickToOpen",
    "clickToRename",
    "openFolderMode",
    "startupMode",
    "startupFolder",
    "dragAction",
    "archiveOpenAction",
    "quickLookMode",
    "showAdvancedArchives",
    "searchContents",
    "disabledMenuItems",
    "keybindings",
    "contextMenuMode",
    "contextMenuOrder",
    "menuOpacity",
    "language",
];

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct AdminSnapshot {
    pub version: u32,
    #[serde(default)]
    pub settings: HashMap<String, String>,
    #[serde(default)]
    pub wallpaper_colors_json: Option<String>,
    #[serde(default)]
    pub system_dark: Option<bool>,
    #[serde(default)]
    pub font_family: Option<String>,
    #[serde(default)]
    pub font_factor: Option<f64>,
    #[serde(default)]
    pub places_json: Option<String>,
}

static ADMIN_IMPORTED: std::sync::OnceLock<Option<AdminSnapshot>> = std::sync::OnceLock::new();

pub fn is_effective_root() -> bool {
    unsafe { libc::geteuid() == 0 }
}

pub fn build_admin_snapshot(
    wallpaper_colors_json: Option<String>,
    system_dark: Option<bool>,
    font_family: Option<String>,
    font_factor: Option<f64>,
    places_json: Option<String>,
) -> Result<String, String> {
    let mut settings = HashMap::new();
    for &key in ADMIN_SETTINGS_ALLOWLIST {
        if let Some(val) = get(key) {
            settings.insert(key.to_string(), val);
        }
    }
    filter_admin_settings(&mut settings);
    let snapshot = AdminSnapshot {
        version: ADMIN_SNAPSHOT_VERSION,
        settings,
        wallpaper_colors_json,
        system_dark,
        font_family,
        font_factor,
        places_json,
    };
    let json = serde_json::to_string(&snapshot)
        .map_err(|e| format!("failed to serialize admin snapshot: {e}"))?;
    if json.len() > ADMIN_SNAPSHOT_MAX_BYTES {
        return Err(format!(
            "admin settings snapshot exceeds {} bytes ({} bytes)",
            ADMIN_SNAPSHOT_MAX_BYTES,
            json.len()
        ));
    }
    Ok(json)
}

pub fn parse_admin_snapshot(raw: &str) -> Option<AdminSnapshot> {
    if raw.is_empty() || raw.len() > ADMIN_SNAPSHOT_MAX_BYTES {
        return None;
    }
    let mut parsed: AdminSnapshot = serde_json::from_str(raw).ok()?;
    if parsed.version != ADMIN_SNAPSHOT_VERSION {
        return None;
    }
    filter_admin_settings(&mut parsed.settings);
    if let Some(ref f) = parsed.font_family {
        if f.len() > 256 {
            parsed.font_family = None;
        }
    }
    parsed.font_factor = parsed
        .font_factor
        .filter(|v| v.is_finite() && (0.8..=1.6).contains(v));
    if let Some(ref w) = parsed.wallpaper_colors_json {
        if serde_json::from_str::<serde_json::Map<String, serde_json::Value>>(w).is_err() {
            parsed.wallpaper_colors_json = None;
        }
    }
    if let Some(ref p) = parsed.places_json {
        parsed.places_json = filter_local_places_json(p);
    }
    Some(parsed)
}

pub fn filter_local_places_json(raw: &str) -> Option<String> {
    let arr: Vec<serde_json::Value> = serde_json::from_str(raw).ok()?;
    let filtered: Vec<serde_json::Value> = arr
        .into_iter()
        .filter_map(|item| {
            let serde_json::Value::Object(mut place) = item else {
                return None;
            };
            let path = place.get("path")?.as_str()?;
            let id = place.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let builtin = matches!(
                (id, path),
                ("pc", "")
                    | ("recent", "recent:///")
                    | ("starred", "starred:///")
                    | ("trash", "trash:///")
            );
            if !(builtin || path.starts_with('/') && !path.contains("://")) {
                return None;
            }
            place.retain(|k, v| match k.as_str() {
                "id" | "kind" | "name" | "path" | "icon" | "system_icon" => v.is_string(),
                "missing" => v.is_boolean(),
                _ => false,
            });
            Some(serde_json::Value::Object(place))
        })
        .collect();
    serde_json::to_string(&filtered).ok()
}

fn filter_admin_settings(settings: &mut HashMap<String, String>) {
    settings.retain(|key, _| ADMIN_SETTINGS_ALLOWLIST.contains(&key.as_str()));
    if let Some(raw) = settings.remove("sidebarCustomTabs") {
        if let Ok(tabs) = serde_json::from_str::<Vec<serde_json::Value>>(&raw) {
            let local_tabs: Vec<_> = tabs
                .into_iter()
                .map(|tab| {
                    let mut local = match tab {
                        serde_json::Value::Object(map) => map,
                        _ => serde_json::Map::new(),
                    };
                    let items = local
                        .remove("items")
                        .and_then(|items| filter_local_places_json(&items.to_string()))
                        .and_then(|items| serde_json::from_str::<serde_json::Value>(&items).ok())
                        .unwrap_or_else(|| serde_json::json!([]));
                    local.retain(|k, v| {
                        matches!(k.as_str(), "id" | "name" | "icon") && v.is_string()
                    });
                    local.insert("items".to_owned(), items);
                    serde_json::Value::Object(local)
                })
                .collect();
            if let Ok(filtered) = serde_json::to_string(&local_tabs) {
                settings.insert("sidebarCustomTabs".to_owned(), filtered);
            }
        }
    }
}

pub fn imported_admin_snapshot() -> Option<&'static AdminSnapshot> {
    if !is_effective_root() {
        return None;
    }
    ADMIN_IMPORTED
        .get_or_init(|| {
            std::env::var(ADMIN_SETTINGS_ENV)
                .ok()
                .and_then(|raw| parse_admin_snapshot(&raw))
        })
        .as_ref()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_rejects_corrupt_wrong_version_and_oversized() {
        assert!(parse_admin_snapshot("").is_none());
        assert!(parse_admin_snapshot("{not json").is_none());
        assert!(parse_admin_snapshot(r#"{"version":99,"settings":{}}"#).is_none());

        let huge = "x".repeat(ADMIN_SNAPSHOT_MAX_BYTES + 1);
        assert!(parse_admin_snapshot(&huge).is_none());
    }

    #[test]
    fn parse_filters_disallowed_keys_and_remote_places() {
        let raw = r##"{
            "version": 1,
            "settings": {
                "fontChoice": "custom",
                "customFontFamily": "JetBrains Mono",
                "panelOpacity": "0.85",
                "sidebarCustomTabs": "[]",
                "sharePassword": "secret",
                "sgdbApiKey": "secret",
                "smbProfiles": "creds",
                "session": "tabs",
                "openWithCustomCommand": "rm -rf"
            },
            "wallpaper_colors_json": "{\"primary\":\"#123456\"}",
            "system_dark": true,
            "font_family": "Inter",
            "places_json": "[{\"name\":\"Home\",\"path\":\"/home/user\"},{\"name\":\"SMB\",\"path\":\"smb://user:pass@host/share\"}]"
        }"##;
        let snap = parse_admin_snapshot(raw).expect("valid snapshot");
        assert_eq!(
            snap.settings.get("fontChoice").map(String::as_str),
            Some("custom")
        );
        assert_eq!(
            snap.settings.get("customFontFamily").map(String::as_str),
            Some("JetBrains Mono")
        );
        assert_eq!(
            snap.settings.get("panelOpacity").map(String::as_str),
            Some("0.85")
        );
        assert_eq!(
            snap.settings.get("sidebarCustomTabs").map(String::as_str),
            Some("[]")
        );
        assert!(!snap.settings.contains_key("sharePassword"));
        assert!(!snap.settings.contains_key("sgdbApiKey"));
        assert!(!snap.settings.contains_key("smbProfiles"));
        assert!(!snap.settings.contains_key("session"));
        assert!(!snap.settings.contains_key("openWithCustomCommand"));
        assert_eq!(snap.system_dark, Some(true));
        assert_eq!(snap.font_family.as_deref(), Some("Inter"));
        let places = snap.places_json.as_deref().unwrap_or("");
        assert!(places.contains("/home/user"));
        assert!(!places.contains("smb://"));
    }

    #[test]
    fn non_root_never_exposes_imported_snapshot() {
        if !is_effective_root() {
            assert!(imported_admin_snapshot().is_none());
        }
    }

    #[test]
    fn virtual_places_survive_without_remote_or_extra_data() {
        let raw = r#"[{"id":"pc","kind":"pc","path":""},{"id":"recent","kind":"recent","path":"recent:///"},{"id":"starred","kind":"starred","path":"starred:///"},{"id":"trash","kind":"trash","path":"trash:///"},{"id":"home","kind":"place","path":"/home/test","password":"secret"},{"id":"remote","path":"smb://user:secret@host/share"}]"#;
        let filtered = filter_local_places_json(raw).unwrap();
        let places: Vec<serde_json::Value> = serde_json::from_str(&filtered).unwrap();
        assert_eq!(places.len(), 5);
        for id in ["pc", "recent", "starred", "trash", "home"] {
            assert!(places.iter().any(|p| p["id"] == id));
        }
        assert!(!filtered.contains("secret"));
        assert!(!filtered.contains("password"));
    }

    #[test]
    fn imported_font_factor_is_bounded() {
        let valid = r#"{"version":1,"font_family":"Sans Serif","font_factor":1.25}"#;
        let snap = parse_admin_snapshot(valid).unwrap();
        assert_eq!(snap.font_family.as_deref(), Some("Sans Serif"));
        assert_eq!(snap.font_factor, Some(1.25));
        let invalid = r#"{"version":1,"font_factor":30}"#;
        assert_eq!(parse_admin_snapshot(invalid).unwrap().font_factor, None);
    }

    #[test]
    fn custom_sidebar_snapshot_excludes_remote_and_unknown_data() {
        let mut settings = HashMap::from([
            ("sidebarCustomTabs".to_owned(), r#"[{"id":"work","name":"Work","password":"secret","items":[{"id":"local","name":"Local","path":"/home/test"},{"id":"remote","path":"smb://user:secret@host/share"}]}]"#.to_owned()),
            ("placesConfig".to_owned(), "private override".to_owned()),
        ]);
        filter_admin_settings(&mut settings);
        assert!(!settings.contains_key("placesConfig"));
        let tabs = &settings["sidebarCustomTabs"];
        assert!(tabs.contains("/home/test"));
        assert!(tabs.contains("Work"));
        assert!(!tabs.contains("secret"));
        assert!(!tabs.contains("remote"));
        assert!(!tabs.contains("password"));
    }

    #[test]
    fn merge_settings_snapshot_preserves_other_window_keys_and_applies_batch() {
        let on_disk = HashMap::from([
            ("otherWindowKey".to_owned(), "keep".to_owned()),
            ("sort_by".to_owned(), "name".to_owned()),
        ]);
        let fallback = HashMap::from([("sort_by".to_owned(), "size".to_owned())]);
        let edits = HashMap::from([
            ("sort_by".to_owned(), "modified".to_owned()),
            ("view_mode".to_owned(), "list".to_owned()),
        ]);
        let merged = merge_settings_snapshot(on_disk, fallback, &edits);
        assert_eq!(
            merged.get("otherWindowKey").map(String::as_str),
            Some("keep")
        );
        assert_eq!(merged.get("sort_by").map(String::as_str), Some("modified"));
        assert_eq!(merged.get("view_mode").map(String::as_str), Some("list"));

        let from_fallback = merge_settings_snapshot(
            HashMap::new(),
            HashMap::from([("a".to_owned(), "1".to_owned())]),
            &HashMap::from([("b".to_owned(), "2".to_owned())]),
        );
        assert_eq!(from_fallback.get("a").map(String::as_str), Some("1"));
        assert_eq!(from_fallback.get("b").map(String::as_str), Some("2"));
    }
}
