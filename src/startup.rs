//! What a window opens with, and which process gets to save the session.
//!
//! Every launch can be its own process, and they all share one saved session.
//! Only the first one reopens and rewrites it; a later one would otherwise
//! restore the same tabs and then replace them with its own on close.

use std::fs::{self, File};
use std::os::fd::AsRawFd;
use std::path::Path;
use std::sync::OnceLock;

use serde_json::{json, Map, Value};

use crate::{state, util};

/// "continue", "current", "addFolder" or "folder"; see qml/settings/BehaviorTab.qml.
const MODE_KEY: &str = "startupMode";
/// A path, "pc://" for This PC, or empty for Home.
const FOLDER_KEY: &str = "startupFolder";
/// The on/off switch that startupMode replaced.
const OLD_RESTORE_KEY: &str = "restoreSession";
const SESSION_KEY: &str = "session";
const THIS_PC: &str = "pc://";

static OWNER: OnceLock<Option<File>> = OnceLock::new();

fn lock_file(path: &Path) -> Option<File> {
    fs::create_dir_all(path.parent()?).ok()?;
    let file = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
        .ok()?;
    // SAFETY: the descriptor belongs to `file`, which outlives the call.
    let locked = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0;
    locked.then_some(file)
}

/// Decided once: a later window must not take over when the first one closes,
/// or it would overwrite the tabs that one had just saved.
fn owns_session() -> bool {
    OWNER
        .get_or_init(|| lock_file(&util::config_home().join("loaf").join("session.lock")))
        .is_some()
}

fn effective_mode(mode: Option<&str>, old_restore: Option<&str>) -> &'static str {
    match mode {
        Some("continue") => "continue",
        Some("current") => "current",
        Some("addFolder") => "addFolder",
        Some("folder") => "folder",
        _ if old_restore == Some("false") => "folder",
        _ => "continue",
    }
}

struct Launch<'a> {
    mode: &'a str,
    /// The chosen folder, already known to exist.
    folder: &'a str,
    this_pc: bool,
    /// Paths are being opened, so no tabs are wanted unless the mode keeps them.
    has_paths: bool,
    geometry_only: bool,
    owner: bool,
}

fn trim_slash(path: &str) -> &str {
    match path.trim_end_matches('/') {
        "" => "/",
        trimmed => trimmed,
    }
}

fn folder_tab(folder: &str) -> Value {
    let state = json!({ "location": folder, "back": [], "forward": [] }).to_string();
    json!({ "states": [state, ""], "split": false, "active": 0 })
}

fn shows(tab: &Value, folder: &str) -> bool {
    tab.get("file").is_none()
        && tab["split"] != Value::Bool(true)
        && tab["states"][0]
            .as_str()
            .and_then(|s| serde_json::from_str::<Value>(s).ok())
            .is_some_and(|s| s["location"] == folder)
}

/// The session qml/main.qml should restore, or "" for none. It is the saved
/// format, plus "pc": true when the current tab should turn into This PC.
fn plan(saved: Option<&str>, launch: &Launch) -> String {
    let mut session: Map<String, Value> = saved
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    let mut tabs = match session.remove("tabs") {
        Some(Value::Array(tabs)) => tabs,
        _ => Vec::new(),
    };
    let mut current = session
        .remove("current")
        .and_then(|v| v.as_u64())
        .map_or(0, |v| v as usize)
        .min(tabs.len().saturating_sub(1));
    let mut added = false;

    if !launch.owner {
        tabs.clear();
    }
    let wants_folder = matches!(launch.mode, "addFolder" | "folder");
    match launch.mode {
        "current" if !tabs.is_empty() => {
            tabs = vec![tabs.swap_remove(current)];
            current = 0;
        }
        "folder" => tabs.clear(),
        _ => {}
    }
    if wants_folder && !launch.has_paths {
        current = match tabs.iter().position(|t| shows(t, launch.folder)) {
            Some(open) => open,
            None => {
                tabs.push(folder_tab(launch.folder));
                tabs.len() - 1
            }
        };
        added = true;
    }
    if launch.geometry_only {
        tabs.clear();
        added = false;
    }

    if !tabs.is_empty() {
        session.insert("tabs".into(), Value::Array(tabs));
        session.insert("current".into(), current.into());
        if added && launch.this_pc {
            session.insert("pc".into(), true.into());
        }
    }
    if session.is_empty() {
        String::new()
    } else {
        Value::Object(session).to_string()
    }
}

/// `portal_only` windows stay hidden until asked for, so they must not claim
/// the session ahead of the window the user actually opens.
pub fn startup_session(geometry_only: bool, has_paths: bool, portal_only: bool) -> String {
    if state::is_effective_root() {
        return String::new();
    }
    let stored = state::get(FOLDER_KEY).unwrap_or_default();
    let this_pc = stored == THIS_PC;
    let folder = if !this_pc && Path::new(&stored).is_absolute() && Path::new(&stored).is_dir() {
        // Tab completion leaves a slash that would hide an already open tab.
        trim_slash(&stored).to_string()
    } else {
        util::home().to_string_lossy().into_owned()
    };
    plan(
        state::get(SESSION_KEY).as_deref(),
        &Launch {
            mode: effective_mode(
                state::get(MODE_KEY).as_deref(),
                state::get(OLD_RESTORE_KEY).as_deref(),
            ),
            folder: &folder,
            this_pc,
            has_paths,
            geometry_only,
            owner: portal_only || owns_session(),
        },
    )
}

pub fn save_session(session: &str) {
    if !state::is_effective_root() && owns_session() {
        state::set(SESSION_KEY, session);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn saved() -> String {
        json!({
            "tabs": [folder_tab("/a"), folder_tab("/b"), folder_tab("/c")],
            "current": 1,
            "width": 900,
        })
        .to_string()
    }

    fn launch(mode: &str) -> Launch<'_> {
        Launch {
            mode,
            folder: "/start",
            this_pc: false,
            has_paths: false,
            geometry_only: false,
            owner: true,
        }
    }

    /// The locations of the planned tabs and which one is current.
    fn opened(out: &str) -> (Vec<String>, u64) {
        let v: Value = serde_json::from_str(out).unwrap();
        let tabs = v["tabs"].as_array().cloned().unwrap_or_default();
        let places = tabs
            .iter()
            .map(|t| {
                let state: Value = serde_json::from_str(t["states"][0].as_str().unwrap()).unwrap();
                state["location"].as_str().unwrap().to_string()
            })
            .collect();
        (places, v["current"].as_u64().unwrap_or(0))
    }

    #[test]
    fn each_mode_picks_its_tabs() {
        let s = saved();
        let run = |mode| opened(&plan(Some(&s), &launch(mode)));
        assert_eq!(
            run("continue"),
            (vec!["/a".into(), "/b".into(), "/c".into()], 1)
        );
        assert_eq!(run("current"), (vec!["/b".into()], 0));
        assert_eq!(
            run("addFolder"),
            (
                vec!["/a".into(), "/b".into(), "/c".into(), "/start".into()],
                3
            )
        );
        assert_eq!(run("folder"), (vec!["/start".into()], 0));
    }

    #[test]
    fn an_open_start_folder_is_focused_not_repeated() {
        let s = saved();
        let mut l = launch("addFolder");
        l.folder = "/c";
        assert_eq!(opened(&plan(Some(&s), &l)).0.len(), 3);
        assert_eq!(opened(&plan(Some(&s), &l)).1, 2);
    }

    #[test]
    fn a_later_window_leaves_the_saved_tabs_alone() {
        let s = saved();
        let mut l = launch("continue");
        l.owner = false;
        assert_eq!(opened(&plan(Some(&s), &l)).0, Vec::<String>::new());
        l.mode = "addFolder";
        assert_eq!(opened(&plan(Some(&s), &l)).0, vec!["/start".to_string()]);
    }

    #[test]
    fn opened_paths_and_geometry_only_add_no_start_folder() {
        let s = saved();
        let mut l = launch("folder");
        l.has_paths = true;
        assert!(opened(&plan(Some(&s), &l)).0.is_empty());
        l.mode = "addFolder";
        assert_eq!(opened(&plan(Some(&s), &l)).0.len(), 3);
        l.geometry_only = true;
        assert!(opened(&plan(Some(&s), &l)).0.is_empty());
    }

    #[test]
    fn this_pc_is_flagged_and_a_first_run_restores_nothing() {
        let mut l = launch("folder");
        l.this_pc = true;
        let v: Value = serde_json::from_str(&plan(None, &l)).unwrap();
        assert_eq!(v["pc"], true);
        assert_eq!(plan(None, &launch("continue")), "");
    }

    #[test]
    fn the_old_switch_still_counts_until_a_mode_is_chosen() {
        assert_eq!(effective_mode(None, Some("false")), "folder");
        assert_eq!(effective_mode(None, None), "continue");
        assert_eq!(effective_mode(Some("current"), Some("false")), "current");
    }

    #[test]
    fn folder_paths_lose_their_trailing_slash() {
        assert_eq!(trim_slash("/a/b/"), "/a/b");
        assert_eq!(trim_slash("/"), "/");
    }

    #[test]
    fn only_one_holder_gets_the_lock() {
        let dir = std::env::temp_dir().join(format!("loaf-lock-test-{}", std::process::id()));
        let path = dir.join("session.lock");
        let first = lock_file(&path);
        assert!(first.is_some());
        assert!(lock_file(&path).is_none());
        drop(first);
        assert!(lock_file(&path).is_some());
        let _ = fs::remove_dir_all(&dir);
    }
}
