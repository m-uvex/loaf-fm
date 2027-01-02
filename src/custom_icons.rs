//! Custom icons for files and folders.
//!
//! An icon is either a picked icon, stored as a JSON spec
//! (`{"kind":"glyph"|"theme","name":..,"color":..,"weight":..}`), or an
//! image copied into `$XDG_DATA_HOME/loaf/custom-icons/`. The mapping
//! (item path -> spec or image path) lives in Loaf's settings, which keeps
//! lookups cheap enough for the file views. Theme icons and images are also
//! written to GIO metadata so Nautilus and Dolphin show them too; Phosphor
//! glyphs only exist inside Loaf.

use crate::{state, util};
use std::collections::HashMap;
use std::fs;
use std::hash::{Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const KEY: &str = "customIcons";
const TYPE_KEY: &str = "fileTypeIcons";

static CACHE: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);
static TYPE_CACHE: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn icons_dir() -> PathBuf {
    util::data_home().join("loaf/custom-icons")
}

/// Only deletes a regular file living strictly inside `dir`, refusing symlinks
/// or paths outside the managed icon directory.
fn remove_managed_icon_in(dir: &Path, path_str: &str) {
    let target = Path::new(path_str);
    if !target.is_absolute() {
        return;
    }
    let Ok(meta) = fs::symlink_metadata(target) else {
        return;
    };
    if meta.file_type().is_symlink() || !meta.is_file() {
        return;
    }
    let (Ok(canon_dir), Ok(canon_target)) = (fs::canonicalize(dir), fs::canonicalize(target))
    else {
        return;
    };
    if canon_target.starts_with(&canon_dir) && canon_target != canon_dir {
        let _ = fs::remove_file(&canon_target);
    }
}

fn remove_managed_icon(path_str: &str) {
    remove_managed_icon_in(&icons_dir(), path_str);
}

fn load() -> HashMap<String, String> {
    state::get(KEY)
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save(map: &HashMap<String, String>) {
    state::set(
        KEY,
        &serde_json::to_string(map).unwrap_or_else(|_| "{}".into()),
    );
}

fn raw(path: &str) -> Option<String> {
    let mut guard = util::lock(&CACHE);
    guard.get_or_insert_with(load).get(path).cloned()
}

fn load_types() -> HashMap<String, String> {
    state::get(TYPE_KEY)
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save_types(map: &HashMap<String, String>) {
    state::set(
        TYPE_KEY,
        &serde_json::to_string(map).unwrap_or_else(|_| "{}".into()),
    );
}

/// The icon setting for a file type category.
/// Returns `"thumbnail"` or a JSON icon spec, or `None` for default.
pub fn type_icon(category: &str) -> Option<String> {
    let mut guard = util::lock(&TYPE_CACHE);
    guard.get_or_insert_with(load_types).get(category).cloned()
}

/// All file type icon settings.
pub fn all_type_icons() -> HashMap<String, String> {
    let mut guard = util::lock(&TYPE_CACHE);
    guard.get_or_insert_with(load_types).clone()
}

/// Sets the icon setting for a file type category.
/// `value` is `"thumbnail"` or a JSON icon spec.
pub fn set_type_icon(category: &str, value: &str) {
    let mut guard = util::lock(&TYPE_CACHE);
    let map = guard.get_or_insert_with(load_types);
    map.insert(category.to_string(), value.to_string());
    save_types(map);
}

/// Clears the icon setting for a file type category (back to default).
pub fn clear_type_icon(category: &str) {
    let mut guard = util::lock(&TYPE_CACHE);
    let map = guard.get_or_insert_with(load_types);
    map.remove(category);
    save_types(map);
}

/// The image used as the icon of `path`, if one was set and still exists.
pub fn get(path: &str) -> Option<String> {
    raw(path).filter(|p| p.starts_with('/') && Path::new(p).is_file())
}

/// The picked icon of `path` as its JSON spec, if it has one.
pub fn spec(path: &str) -> Option<String> {
    raw(path).filter(|s| s.starts_with('{'))
}

/// Uses a picked icon for `path`. `spec_json` is
/// `{"kind":"glyph"|"theme","name":..,"color":..,"weight":..}`.
pub fn set_spec(path: &str, spec_json: &str) -> Result<(), String> {
    if !Path::new(path).exists() {
        return Err(format!("{path} does not exist"));
    }
    let v: serde_json::Value = serde_json::from_str(spec_json).map_err(|e| e.to_string())?;
    let kind = v["kind"].as_str().unwrap_or("");
    let name = v["name"].as_str().unwrap_or("");
    if !matches!(kind, "glyph" | "theme") || name.is_empty() {
        return Err("invalid icon".into());
    }
    let clean = serde_json::json!({
        "kind": kind,
        "name": name,
        "color": v["color"].as_str().unwrap_or(""),
        "weight": v["weight"].as_str().unwrap_or(""),
    })
    .to_string();
    let old = {
        let mut guard = util::lock(&CACHE);
        let map = guard.get_or_insert_with(load);
        let old = map.insert(path.to_string(), clean);
        save(map);
        old
    };
    if let Some(old) = old.filter(|o| o.starts_with('/')) {
        remove_managed_icon(&old);
    }
    gio_set(path, None);
    if kind == "theme" {
        gio_set_name(path, Some(name));
    }
    Ok(())
}

fn gio_set_name(path: &str, name: Option<&str>) {
    let Some(gio) = util::which("gio") else {
        return;
    };
    let mut cmd = std::process::Command::new(gio);
    cmd.arg("set");
    match name {
        Some(n) => {
            cmd.arg(path).arg("metadata::custom-icon-name").arg(n);
        }
        None => {
            cmd.args(["-t", "unset"])
                .arg(path)
                .arg("metadata::custom-icon-name");
        }
    }
    let _ = cmd
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
}

fn gio_set(path: &str, icon: Option<&Path>) {
    let Some(gio) = util::which("gio") else {
        return;
    };
    let mut cmd = std::process::Command::new(gio);
    cmd.arg("set");
    match icon {
        Some(icon) => {
            cmd.arg(path)
                .arg("metadata::custom-icon")
                .arg(crate::portal::uri::path_to_file_uri(icon));
        }
        None => {
            cmd.args(["-t", "unset"])
                .arg(path)
                .arg("metadata::custom-icon");
        }
    }
    let _ = cmd
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
}

/// Copies `image` into `dir` under a name derived from `path`.
fn store_copy(dir: &Path, path: &str, image: &Path) -> Result<PathBuf, String> {
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let mut h = std::collections::hash_map::DefaultHasher::new();
    path.hash(&mut h);
    let ext = image
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_lowercase())
        .unwrap_or_else(|| "png".into());
    // A new name per change, so thumbnail caches keyed by path never show
    // the previous image.
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let dest = dir.join(format!("{:016x}-{stamp}.{ext}", h.finish()));
    fs::copy(image, &dest).map_err(|e| e.to_string())?;
    Ok(dest)
}

/// Uses a copy of `image` as the icon of `path`.
pub fn set(path: &str, image: &Path) -> Result<(), String> {
    if !Path::new(path).exists() {
        return Err(format!("{path} does not exist"));
    }
    if !image.is_file() {
        return Err(format!("{} is not a file", image.display()));
    }
    let dest = store_copy(&icons_dir(), path, image)?;

    let old = {
        let mut guard = util::lock(&CACHE);
        let map = guard.get_or_insert_with(load);
        let old = map.insert(path.to_string(), dest.to_string_lossy().to_string());
        save(map);
        old
    };
    if let Some(old) = old {
        remove_managed_icon(&old);
    }
    gio_set(path, Some(&dest));
    Ok(())
}

/// Keeps the icon of an item that was renamed or moved from `from` to `to`.
/// GIO metadata is stored per path, so it is written again for `to`.
pub fn moved(from: &str, to: &str) {
    let icon = {
        let mut guard = util::lock(&CACHE);
        let map = guard.get_or_insert_with(load);
        let Some(icon) = map.remove(from) else {
            return;
        };
        map.insert(to.to_string(), icon.clone());
        save(map);
        icon
    };
    if icon.starts_with('/') {
        gio_set(to, Some(Path::new(&icon)));
    } else if let Ok(v) = serde_json::from_str::<serde_json::Value>(&icon) {
        if v["kind"] == "theme" {
            gio_set_name(to, v["name"].as_str());
        }
    }
}

/// Goes back to the normal icon for `path`.
pub fn clear(path: &str) {
    let old = {
        let mut guard = util::lock(&CACHE);
        let map = guard.get_or_insert_with(load);
        let old = map.remove(path);
        save(map);
        old
    };
    if let Some(old) = old.filter(|o| o.starts_with('/')) {
        remove_managed_icon(&old);
    }
    gio_set(path, None);
    gio_set_name(path, None);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn copies_get_distinct_names() {
        let tmp = std::env::temp_dir().join(format!("loaf-icons-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let img = tmp.join("Pic.PNG");
        fs::write(&img, b"img").unwrap();
        let a = store_copy(&tmp.join("icons"), "/x/folder", &img).unwrap();
        let b = store_copy(&tmp.join("icons"), "/x/folder", &img).unwrap();
        assert_ne!(a, b);
        assert_eq!(a.extension().unwrap(), "png");
        assert_eq!(fs::read(&a).unwrap(), b"img");
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn remove_managed_icon_refuses_outside_and_symlinks() {
        let tmp = std::env::temp_dir().join(format!("loaf-icons-guard-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        let dir = tmp.join("managed");
        fs::create_dir_all(&dir).unwrap();
        let outside = tmp.join("precious.png");
        fs::write(&outside, b"keep").unwrap();
        let inside = dir.join("ok.png");
        fs::write(&inside, b"del").unwrap();
        let link = dir.join("link.png");
        std::os::unix::fs::symlink(&outside, &link).unwrap();

        remove_managed_icon_in(&dir, &outside.to_string_lossy());
        remove_managed_icon_in(&dir, &link.to_string_lossy());
        remove_managed_icon_in(&dir, &inside.to_string_lossy());

        assert!(outside.exists(), "outside file must never be deleted");
        assert!(
            link.symlink_metadata().is_ok(),
            "symlink must not be removed"
        );
        assert!(!inside.exists(), "managed icon should be removed");
        let _ = fs::remove_dir_all(&tmp);
    }
}
