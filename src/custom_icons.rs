//! Custom icons for files and folders.
//!
//! The chosen image is copied into `$XDG_DATA_HOME/loaf/custom-icons/` so the
//! icon survives the original image being moved or deleted. The mapping
//! (item path -> copied image) lives in Loaf's settings, which keeps lookups
//! cheap enough for the file views. It is also written to the GIO
//! `metadata::custom-icon` attribute so Nautilus and Dolphin show it too.

use crate::{state, util};
use std::collections::HashMap;
use std::fs;
use std::hash::{Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const KEY: &str = "customIcons";

static CACHE: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn icons_dir() -> PathBuf {
    util::data_home().join("loaf/custom-icons")
}

fn load() -> HashMap<String, String> {
    state::get(KEY)
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save(map: &HashMap<String, String>) {
    state::set(KEY, &serde_json::to_string(map).unwrap_or_else(|_| "{}".into()));
}

/// The image used as the icon of `path`, if one was set and still exists.
pub fn get(path: &str) -> Option<String> {
    let mut guard = util::lock(&CACHE);
    let map = guard.get_or_insert_with(load);
    map.get(path).filter(|p| Path::new(p).is_file()).cloned()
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
            cmd.args(["-t", "unset"]).arg(path).arg("metadata::custom-icon");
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
        let _ = fs::remove_file(old);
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
    gio_set(to, Some(Path::new(&icon)));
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
    if let Some(old) = old {
        let _ = fs::remove_file(old);
    }
    gio_set(path, None);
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
}
