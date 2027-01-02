//! Freedesktop icon theme lookup (Icon Theme Specification).
//!
//! Resolves an icon name ("folder-download", "text-x-python") to a file in
//! the active theme, following `Inherits=` chains and falling back through
//! shorter names ("text-x-python" -> "text-x" -> "text") and finally
//! `hicolor`. Results are cached per (theme, name, size).

use crate::util::{self, lock};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

/// Folders that may contain icon themes, highest priority first.
pub fn base_dirs() -> Vec<PathBuf> {
    let mut v = vec![util::home().join(".icons"), util::data_home().join("icons")];
    v.extend(util::data_dirs().into_iter().map(|d| d.join("icons")));
    v.push(PathBuf::from("/usr/share/pixmaps"));
    v.dedup();
    v
}

#[derive(Clone, Debug)]
struct SubDir {
    path: String,
    size: u32,
    min: u32,
    max: u32,
    threshold: u32,
    kind: String,
    scale: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct IconLoc {
    dir_idx: u32,
    root_idx: u16,
    ext_idx: u16,
}

#[derive(Debug, Default)]
struct Theme {
    /// Every base dir that has a folder for this theme.
    roots: Vec<PathBuf>,
    dirs: Vec<SubDir>,
    inherits: Vec<String>,
    /// Lazily scanned stem -> sorted (dir_idx, root_idx, ext_idx) locations.
    stem_index: OnceLock<HashMap<String, Vec<IconLoc>>>,
}

impl Theme {
    fn index(&self) -> &HashMap<String, Vec<IconLoc>> {
        self.stem_index.get_or_init(|| {
            let mut map: HashMap<String, Vec<IconLoc>> = HashMap::new();
            for (dir_idx, d) in self.dirs.iter().enumerate() {
                let Ok(dir_idx_u32) = u32::try_from(dir_idx) else {
                    break;
                };
                for (root_idx, root) in self.roots.iter().enumerate() {
                    let Ok(root_idx_u16) = u16::try_from(root_idx) else {
                        break;
                    };
                    let Ok(entries) = fs::read_dir(root.join(&d.path)) else {
                        continue;
                    };
                    for entry in entries.flatten() {
                        let file = entry.file_name().to_string_lossy().to_string();
                        let Some((stem, ext)) = file.rsplit_once('.') else {
                            continue;
                        };
                        if stem.is_empty() {
                            continue;
                        }
                        let Some(ext_idx) = EXTS.iter().position(|e| *e == ext) else {
                            continue;
                        };
                        map.entry(stem.to_string()).or_default().push(IconLoc {
                            dir_idx: dir_idx_u32,
                            root_idx: root_idx_u16,
                            ext_idx: ext_idx as u16,
                        });
                    }
                }
            }
            for locs in map.values_mut() {
                locs.sort_unstable();
            }
            map
        })
    }
}

const MAX_ICON_CACHE_ENTRIES: usize = 2048;

#[derive(Default)]
struct IconCache {
    tick: u64,
    entries: HashMap<IconCacheKey, (String, u64)>,
}

impl IconCache {
    fn get(&mut self, key: &IconCacheKey) -> Option<String> {
        let entry = self.entries.get_mut(key)?;
        self.tick = self.tick.wrapping_add(1);
        entry.1 = self.tick;
        Some(entry.0.clone())
    }

    fn insert(&mut self, key: IconCacheKey, value: String) {
        self.tick = self.tick.wrapping_add(1);
        self.entries.insert(key, (value, self.tick));
        if self.entries.len() > MAX_ICON_CACHE_ENTRIES {
            let mut ages: Vec<u64> = self.entries.values().map(|(_, t)| *t).collect();
            ages.sort_unstable();
            let evict_count = self.entries.len() - (MAX_ICON_CACHE_ENTRIES * 3 / 4);
            if let Some(&cutoff) = ages.get(evict_count) {
                self.entries.retain(|_, (_, t)| *t >= cutoff);
            }
        }
    }

    fn clear(&mut self) {
        self.entries.clear();
        self.tick = 0;
    }
}

type IconCacheKey = (String, String, u32);
static THEMES: Mutex<Option<HashMap<String, Option<Arc<Theme>>>>> = Mutex::new(None);
static CACHE: Mutex<Option<IconCache>> = Mutex::new(None);

fn parse_index(content: &str) -> (Vec<SubDir>, Vec<String>) {
    let mut sections: HashMap<String, HashMap<String, String>> = HashMap::new();
    let mut current = String::new();
    for line in content.lines() {
        let line = line.trim();
        if line.starts_with('#') || line.is_empty() {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            current = line[1..line.len() - 1].to_string();
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            sections
                .entry(current.clone())
                .or_default()
                .insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    let main = sections.get("Icon Theme").cloned().unwrap_or_default();
    let list = |key: &str| -> Vec<String> {
        main.get(key)
            .map(|v| {
                v.split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            })
            .unwrap_or_default()
    };
    let mut names = list("Directories");
    names.extend(list("ScaledDirectories"));
    let mut dirs = Vec::new();
    for name in names {
        let Some(sec) = sections.get(&name) else {
            continue;
        };
        let num = |k: &str, d: u32| sec.get(k).and_then(|v| v.parse().ok()).unwrap_or(d);
        let size = num("Size", 48);
        dirs.push(SubDir {
            path: name.clone(),
            size,
            min: num("MinSize", size),
            max: num("MaxSize", size),
            threshold: num("Threshold", 2),
            kind: sec
                .get("Type")
                .cloned()
                .unwrap_or_else(|| "Threshold".into()),
            scale: num("Scale", 1),
        });
    }
    (dirs, list("Inherits"))
}

fn load_theme(name: &str) -> Option<Arc<Theme>> {
    if let Some(hit) = lock(&THEMES).get_or_insert_with(HashMap::new).get(name) {
        return hit.clone();
    }
    let mut theme = Theme::default();
    let mut parsed = false;
    for base in base_dirs() {
        let root = base.join(name);
        if !root.is_dir() {
            continue;
        }
        theme.roots.push(root.clone());
        if !parsed {
            if let Ok(c) = fs::read_to_string(root.join("index.theme")) {
                let (dirs, inherits) = parse_index(&c);
                theme.dirs = dirs;
                theme.inherits = inherits;
                parsed = true;
            }
        }
    }
    let result = if parsed { Some(Arc::new(theme)) } else { None };
    lock(&THEMES)
        .get_or_insert_with(HashMap::new)
        .insert(name.to_string(), result.clone());
    result
}

fn matches_size(d: &SubDir, size: u32) -> bool {
    if d.scale != 1 {
        return false;
    }
    match d.kind.as_str() {
        "Fixed" => d.size == size,
        "Scalable" => d.min <= size && size <= d.max,
        _ => d.size.saturating_sub(d.threshold) <= size && size <= d.size + d.threshold,
    }
}

fn size_distance(d: &SubDir, size: u32) -> u32 {
    match d.kind.as_str() {
        "Scalable" if size < d.min => d.min - size,
        "Scalable" if size > d.max => size - d.max,
        "Scalable" => 0,
        "Threshold" if size + d.threshold < d.size => d.size - d.threshold - size,
        "Threshold" if size > d.size + d.threshold => size - d.size - d.threshold,
        _ => d.size.abs_diff(size),
    }
}

const EXTS: [&str; 3] = ["svg", "png", "xpm"];

fn lookup_in(theme: &Theme, name: &str, size: u32) -> Option<PathBuf> {
    let locs = theme.index().get(name)?;
    let build = |loc: &IconLoc| -> PathBuf {
        let d = &theme.dirs[loc.dir_idx as usize];
        let root = &theme.roots[loc.root_idx as usize];
        let ext = EXTS[loc.ext_idx as usize];
        root.join(&d.path).join(format!("{}.{}", name, ext))
    };

    // Locations are sorted by (dir_idx, root_idx, ext_idx), so the first size
    // match preserves the original directory/root/extension priority with zero stat() calls.
    for loc in locs {
        if matches_size(&theme.dirs[loc.dir_idx as usize], size) {
            return Some(build(loc));
        }
    }
    let mut best: Option<(u32, &IconLoc)> = None;
    for loc in locs {
        let dist = size_distance(&theme.dirs[loc.dir_idx as usize], size);
        if best.is_none_or(|(b, _)| dist < b) {
            best = Some((dist, loc));
        }
    }
    best.map(|(_, loc)| build(loc))
}

fn lookup_chain(
    theme_name: &str,
    name: &str,
    size: u32,
    depth: usize,
    visited: &mut Vec<String>,
) -> Option<PathBuf> {
    if depth > 8 || visited.iter().any(|v| v == theme_name) {
        return None;
    }
    visited.push(theme_name.to_string());
    let theme = load_theme(theme_name)?;
    if let Some(p) = lookup_in(&theme, name, size) {
        return Some(p);
    }
    for parent in &theme.inherits {
        if let Some(p) = lookup_chain(parent, name, size, depth + 1, visited) {
            return Some(p);
        }
    }
    None
}

/// Candidate names to try for `name`, most specific first. Symbolic and
/// regular variants are both tried so either kind of theme works.
pub fn fallback_names(name: &str) -> Vec<String> {
    let mut out = Vec::new();
    let (base, symbolic) = match name.strip_suffix("-symbolic") {
        Some(b) => (b.to_string(), true),
        None => (name.to_string(), false),
    };
    let mut cur = base.clone();
    loop {
        if symbolic {
            out.push(format!("{}-symbolic", cur));
            out.push(cur.clone());
        } else {
            out.push(cur.clone());
            out.push(format!("{}-symbolic", cur));
        }
        match cur.rfind('-') {
            Some(i) if i > 0 => cur.truncate(i),
            _ => break,
        }
    }
    out
}

/// Resolves `name` in `theme` (then hicolor), returning a `file://` URL or
/// an empty string when nothing matches.
pub fn resolve(theme: &str, name: &str, size: u32) -> String {
    if name.is_empty() {
        return String::new();
    }
    let key = (theme.to_string(), name.to_string(), size);
    if let Some(hit) = lock(&CACHE)
        .get_or_insert_with(IconCache::default)
        .get(&key)
    {
        return hit;
    }
    let mut found = None;
    'outer: for candidate in fallback_names(name) {
        for t in [theme, "hicolor"] {
            if let Some(p) = lookup_chain(t, &candidate, size, 0, &mut Vec::new()) {
                found = Some(p);
                break 'outer;
            }
        }
        // Unthemed icons in /usr/share/pixmaps.
        for ext in EXTS {
            let p = PathBuf::from("/usr/share/pixmaps").join(format!("{}.{}", candidate, ext));
            if p.is_file() {
                found = Some(p);
                break 'outer;
            }
        }
    }
    let url = found
        .map(|p| format!("file://{}", crate::trash::encode_path(&p)))
        .unwrap_or_default();
    lock(&CACHE)
        .get_or_insert_with(IconCache::default)
        .insert(key, url.clone());
    url
}

fn portal_icon_theme() -> Option<String> {
    crate::native::portal_icon_theme()
}

fn qt_icon_theme(hint: &str) -> Option<String> {
    let trimmed = hint.trim();
    if !trimmed.is_empty() && trimmed != "hicolor" {
        return Some(trimmed.to_string());
    }
    crate::native::qt_system_icon_theme()
}

fn ini_value(path: &Path, group: &str, key: &str) -> Option<String> {
    let content = fs::read_to_string(path).ok()?;
    let mut in_group = false;
    for line in content.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_group = line == group;
            continue;
        }
        if in_group {
            if let Some((k, v)) = line.split_once('=') {
                if k.trim() == key && !v.trim().is_empty() {
                    return Some(v.trim().trim_matches('"').to_string());
                }
            }
        }
    }
    None
}

/// Installed icon themes as (folder name, display name), sorted by display
/// name. Cursor-only themes (no `Directories`) and `Hidden` ones are skipped.
pub fn installed_themes() -> Vec<(String, String)> {
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    for base in base_dirs() {
        let Ok(entries) = fs::read_dir(&base) else {
            continue;
        };
        for entry in entries.flatten() {
            let id = entry.file_name().to_string_lossy().to_string();
            let index = entry.path().join("index.theme");
            if seen.contains(&id) || !index.is_file() {
                continue;
            }
            seen.insert(id.clone());
            let get = |key: &str| ini_value(&index, "[Icon Theme]", key);
            if get("Directories").is_none() || get("Hidden").is_some_and(|h| h == "true") {
                continue;
            }
            let name = get("Name").unwrap_or_else(|| id.clone());
            out.push((id, name));
        }
    }
    out.sort_by_key(|(_, name)| name.to_lowercase());
    out
}

/// Every icon name in `theme` itself (not inherited themes), sorted, for
/// the icon picker. Symbolic variants are left out: they are monochrome
/// duplicates of the full-color icons.
pub fn theme_icon_names(theme: &str) -> Vec<String> {
    let Some(t) = load_theme(theme) else {
        return Vec::new();
    };
    let mut names: Vec<String> = t
        .index()
        .keys()
        .filter(|stem| !stem.ends_with("-symbolic"))
        .cloned()
        .collect();
    names.sort();
    names
}

static SYSTEM_THEME: Mutex<Option<String>> = Mutex::new(None);

pub fn reload_system_theme() {
    *lock(&SYSTEM_THEME) = None;
    if let Some(themes) = lock(&THEMES).as_mut() {
        themes.clear();
    }
    if let Some(cache) = lock(&CACHE).as_mut() {
        cache.clear();
    }
}

/// The desktop's icon theme name.
pub fn system_theme() -> String {
    system_theme_with_hint("")
}

pub fn system_theme_with_hint(qt_theme_hint: &str) -> String {
    if let Some(t) = lock(&SYSTEM_THEME).as_ref() {
        return t.clone();
    }
    let t = detect_system_theme(qt_theme_hint);
    *lock(&SYSTEM_THEME) = Some(t.clone());
    t
}

fn detect_system_theme(qt_theme_hint: &str) -> String {
    if let Ok(t) = std::env::var("LOAF_ICON_THEME") {
        if !t.is_empty() {
            return t;
        }
    }
    let cfg = util::config_home();
    let desktop = std::env::var("XDG_CURRENT_DESKTOP")
        .unwrap_or_default()
        .to_uppercase();
    let kde = || ini_value(&cfg.join("kdeglobals"), "[Icons]", "Theme");
    let gtk = || {
        ini_value(
            &cfg.join("gtk-4.0/settings.ini"),
            "[Settings]",
            "gtk-icon-theme-name",
        )
        .or_else(|| {
            ini_value(
                &cfg.join("gtk-3.0/settings.ini"),
                "[Settings]",
                "gtk-icon-theme-name",
            )
        })
    };
    let picked = if desktop.contains("KDE") {
        kde()
            .or_else(|| qt_icon_theme(qt_theme_hint))
            .or_else(portal_icon_theme)
            .or_else(gtk)
    } else {
        portal_icon_theme()
            .or_else(|| qt_icon_theme(qt_theme_hint))
            .or_else(gtk)
            .or_else(kde)
    };
    picked
        .filter(|t| load_theme(t).is_some())
        .unwrap_or_else(|| {
            if load_theme("Adwaita").is_some() {
                "Adwaita".into()
            } else {
                "hicolor".into()
            }
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fallback_order() {
        assert_eq!(
            fallback_names("text-x-python"),
            vec![
                "text-x-python",
                "text-x-python-symbolic",
                "text-x",
                "text-x-symbolic",
                "text",
                "text-symbolic"
            ]
        );
        assert_eq!(
            fallback_names("go-next-symbolic")[..2],
            ["go-next-symbolic".to_string(), "go-next".to_string()]
        );
    }

    #[test]
    fn index_parsing_and_sizes() {
        let (dirs, inh) = parse_index(
            "[Icon Theme]\nName=T\nInherits=Adwaita, hicolor\nDirectories=48x48/places,scalable/places\n\n[48x48/places]\nSize=48\nType=Fixed\n\n[scalable/places]\nSize=16\nMinSize=8\nMaxSize=512\nType=Scalable\n",
        );
        assert_eq!(inh, vec!["Adwaita", "hicolor"]);
        assert_eq!(dirs.len(), 2);
        assert!(matches_size(&dirs[0], 48) && !matches_size(&dirs[0], 32));
        assert!(matches_size(&dirs[1], 100));
    }

    #[test]
    fn installed_themes_are_loadable() {
        for (id, _) in installed_themes() {
            assert!(load_theme(&id).is_some(), "{}", id);
        }
    }

    #[test]
    fn resolves_on_this_machine() {
        // Every Linux desktop ships hicolor/Adwaita with a folder icon.
        let theme = system_theme();
        let url = resolve(&theme, "folder", 48);
        assert!(url.is_empty() || url.starts_with("file:///"), "{}", url);
    }

    #[test]
    fn fallback_lookup_preserves_higher_priority_theme_root() {
        let base = std::env::temp_dir().join(format!("loaf-icon-root-prio-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let high = base.join("high");
        let low = base.join("low");
        fs::create_dir_all(high.join("32x32/apps")).unwrap();
        fs::create_dir_all(low.join("32x32/apps")).unwrap();
        let hi_icon = high.join("32x32/apps/demo.svg");
        let lo_icon = low.join("32x32/apps/demo.png");
        fs::write(&hi_icon, b"<svg/>").unwrap();
        fs::write(&lo_icon, b"png").unwrap();

        let theme = Theme {
            roots: vec![high, low],
            dirs: vec![SubDir {
                path: "32x32/apps".into(),
                size: 32,
                scale: 1,
                min: 32,
                max: 32,
                threshold: 2,
                kind: "Fixed".into(),
            }],
            inherits: vec![],
            stem_index: OnceLock::new(),
        };
        // Ask for size 64 so exact-size pass misses and fallback pass runs.
        assert_eq!(lookup_in(&theme, "demo", 64), Some(hi_icon));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn indexed_lookup_preserves_root_and_extension_priority() {
        let base = std::env::temp_dir().join(format!("loaf-icons-idx-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let root_user = base.join("user");
        let root_sys = base.join("sys");
        fs::create_dir_all(root_user.join("48x48/places")).unwrap();
        fs::create_dir_all(root_sys.join("48x48/places")).unwrap();
        fs::write(root_user.join("48x48/places/folder.png"), b"").unwrap();
        fs::write(root_sys.join("48x48/places/folder.svg"), b"").unwrap();

        let theme = Theme {
            roots: vec![root_user.clone(), root_sys],
            dirs: vec![SubDir {
                path: "48x48/places".into(),
                size: 48,
                min: 48,
                max: 48,
                threshold: 2,
                kind: "Fixed".into(),
                scale: 1,
            }],
            inherits: Vec::new(),
            stem_index: OnceLock::new(),
        };
        assert_eq!(
            lookup_in(&theme, "folder", 48),
            Some(root_user.join("48x48/places/folder.png"))
        );
        assert_eq!(
            lookup_in(&theme, "folder", 64),
            Some(root_user.join("48x48/places/folder.png"))
        );
        assert_eq!(lookup_in(&theme, "missing-icon", 48), None);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn icon_cache_bounds_entries_and_reload_clears_caches() {
        let mut cache = IconCache::default();
        for i in 0..(MAX_ICON_CACHE_ENTRIES + 32) {
            cache.insert(
                ("t".into(), format!("icon-{i}"), 48),
                format!("file:///{i}"),
            );
        }
        assert!(cache.entries.len() <= MAX_ICON_CACHE_ENTRIES);

        let key = ("__test_reload__".into(), "folder".into(), 48);
        lock(&CACHE)
            .get_or_insert_with(IconCache::default)
            .insert(key.clone(), "file:///stale".into());
        reload_system_theme();
        assert!(lock(&CACHE)
            .get_or_insert_with(IconCache::default)
            .get(&key)
            .is_none());
    }
}
