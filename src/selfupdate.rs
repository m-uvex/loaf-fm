//! In-app updates from GitHub release assets.
//!
//! Loaf downloads the prebuilt binary (or AppImage) for its channel, checks it
//! against the release's SHA256SUMS, and swaps it into place. The running
//! window keeps its old image; the new build starts on the next launch.
//! Nothing is compiled and no git checkout is touched.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{state, util};

const REPO: &str = "m-uvex/loaf-fm";
/// "stable" for tagged releases, "nightly" for the rolling build. Set by the
/// nightly workflow through LOAF_CHANNEL; everything else builds as stable.
const BUILD_CHANNEL: &str = env!("LOAF_CHANNEL");
/// Short commit the binary was built from, or "unknown".
const BUILD_COMMIT: &str = env!("LOAF_BUILD_COMMIT");
/// Set to "1" by release.yml only, so a hand build never passes as a release.
const OFFICIAL_MARKER: Option<&str> = option_env!("LOAF_OFFICIAL");
const CHANNEL_KEY: &str = "updateChannel";
/// The version whose notes were last shown; written by qml/main.qml too.
const SEEN_KEY: &str = "seenUpdateNotes";
static RUNNING: AtomicBool = AtomicBool::new(false);
static LAUNCHED: OnceLock<u64> = OnceLock::new();
static NOTES: Mutex<NotesFetch> = Mutex::new(NotesFetch {
    state: "",
    message: String::new(),
});
static NOTES_CHECKED: AtomicBool = AtomicBool::new(false);

struct NotesFetch {
    /// "", loading, ready, none or error
    state: &'static str,
    message: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(default)]
struct Notes {
    notes: String,
    url: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Status {
    /// idle, checking, downloading, available, uptodate, ready, managed, error
    pub state: String,
    pub message: String,
    pub channel: String,
    /// What this build is: "0.5.0" or "Nightly (abc1234)".
    pub label: String,
    /// What the channel currently publishes.
    pub remote: String,
    /// Who manages this install when Loaf can't update it itself, e.g. "Nix".
    pub manager: String,
    /// Release notes of the running build, never of a newer one.
    pub notes: String,
    pub notes_version: String,
    pub notes_url: String,
    /// Notes and release page for a newer version waiting to be installed.
    pub update_notes: String,
    pub update_url: String,
    /// "", loading, ready, none or error
    pub notes_state: String,
    pub notes_message: String,
    /// How this binary was made: release, nightly, debug or local.
    pub build_kind: String,
    pub version: String,
    /// Empty when the source had no git history.
    pub commit: String,
    pub updated_at: u64,
}

/// Label for the running build, shown in About.
pub fn build_label() -> String {
    if BUILD_CHANNEL == "nightly" {
        nightly_label(BUILD_COMMIT)
    } else {
        env!("CARGO_PKG_VERSION").to_string()
    }
}

fn build_kind(debug: bool, channel: &str, official: Option<&str>) -> &'static str {
    if debug {
        "debug"
    } else if channel == "nightly" {
        "nightly"
    } else if official == Some("1") {
        "release"
    } else {
        "local"
    }
}

/// git may print more than seven characters and GitHub sends forty, so both
/// sides of a comparison are cut to the same length.
fn short_commit(commit: &str) -> String {
    commit.trim().chars().take(7).collect()
}

fn nightly_label(commit: &str) -> String {
    let commit = short_commit(commit);
    if commit.is_empty() || commit == "unknown" {
        "Nightly latest".to_string()
    } else {
        format!("Nightly ({commit})")
    }
}

/// The channel to follow: the user's choice, else the channel this build came from.
pub fn channel() -> String {
    match state::get(CHANNEL_KEY).as_deref() {
        Some("stable") => "stable".to_string(),
        Some("nightly") => "nightly".to_string(),
        _ => BUILD_CHANNEL.to_string(),
    }
}

/// When this process first asked for status, which is close to its launch.
fn launched_at() -> u64 {
    *LAUNCHED.get_or_init(now)
}

fn status_path() -> PathBuf {
    util::config_home().join("loaf").join("update-status.json")
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn read_status() -> Status {
    fs::read_to_string(status_path())
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_else(|| Status {
            state: "idle".to_string(),
            ..Status::default()
        })
}

fn write_status(status: &Status) {
    let path = status_path();
    if let Some(dir) = path.parent() {
        let _ = fs::create_dir_all(dir);
    }
    let tmp = path.with_extension("json.tmp");
    if let Ok(text) = serde_json::to_string(status) {
        if fs::write(&tmp, text).is_ok() {
            let _ = fs::rename(&tmp, &path);
        }
    }
}

fn set_state(state_name: &str, message: &str) {
    let mut status = read_status();
    status.state = state_name.to_string();
    status.message = message.to_string();
    status.channel = channel();
    status.label = build_label();
    status.updated_at = now();
    write_status(&status);
}

fn set_outcome(outcome: Outcome) {
    let mut status = read_status();
    status.state = outcome.state;
    status.message = outcome.message;
    status.channel = channel();
    status.label = build_label();
    if !outcome.remote.is_empty() {
        status.remote = outcome.remote;
    }
    status.update_notes = outcome.update_notes;
    status.update_url = outcome.update_url;
    status.updated_at = now();
    write_status(&status);
}

/// Status for the UI. A worker that died mid-run is reported as idle rather
/// than leaving the controls busy forever.
pub fn status_json() -> String {
    let mut status = read_status();
    let busy = matches!(status.state.as_str(), "checking" | "downloading");
    if busy && !RUNNING.load(Ordering::SeqCst) {
        status.state = "idle".to_string();
    }
    // Installs this updater leaves alone are reported straight from detection.
    if let Err(unsupported) = install() {
        status.state = unsupported.state.to_string();
        status.message = unsupported.message.clone();
        status.manager = unsupported.manager.clone();
    }
    // "ready" from an earlier run is already in use: this process started after it.
    if status.state == "ready" && status.updated_at < launched_at() {
        status.state = "idle".to_string();
        status.message = String::new();
    }
    status.channel = channel();
    status.label = build_label();
    status.build_kind =
        build_kind(cfg!(debug_assertions), BUILD_CHANNEL, OFFICIAL_MARKER).to_string();
    status.version = env!("CARGO_PKG_VERSION").to_string();
    status.commit = if BUILD_COMMIT == "unknown" {
        String::new()
    } else {
        short_commit(BUILD_COMMIT)
    };
    check_notes_once(&status.label);
    fill_notes(&mut status);
    serde_json::to_string(&status).unwrap_or_else(|_| "{}".to_string())
}

fn notes_path() -> PathBuf {
    util::config_home().join("loaf").join("release-notes.json")
}

fn read_notes() -> BTreeMap<String, Notes> {
    fs::read_to_string(notes_path())
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

/// Keeps only the running build's notes and the ones being added, which are
/// those of an update waiting for a restart.
fn store_notes(label: &str, notes: Notes) {
    let running = build_label();
    let mut all = read_notes();
    all.retain(|key, _| *key == running);
    all.insert(label.to_string(), notes);
    if let Ok(text) = serde_json::to_string(&all) {
        let _ = util::write_atomic(&notes_path(), text.as_bytes());
    }
}

fn fill_notes(status: &mut Status) {
    let cached = read_notes().remove(&status.label);
    let fetch = util::lock(&NOTES);
    status.notes_state = fetch.state.to_string();
    status.notes_message = fetch.message.clone();
    status.notes = String::new();
    status.notes_version = String::new();
    status.notes_url = String::new();
    if let Some(found) = cached {
        status.notes_state = "ready".to_string();
        status.notes = found.notes;
        status.notes_url = found.url;
        status.notes_version = status.label.clone();
    }
}

/// A first run has nothing that changed since the last one.
fn is_fresh_install(seen: Option<&str>, session: Option<&str>) -> bool {
    seen.unwrap_or("").is_empty() && session.unwrap_or("").is_empty()
}

/// Once per process, gets the notes the dialog will want to show by itself:
/// those of a version the user has not seen yet.
fn check_notes_once(label: &str) {
    if NOTES_CHECKED.swap(true, Ordering::SeqCst) || state::is_effective_root() {
        return;
    }
    let seen = state::get(SEEN_KEY);
    if is_fresh_install(seen.as_deref(), state::get("session").as_deref()) {
        state::set(SEEN_KEY, label);
    } else if seen.as_deref() != Some(label) {
        fetch_notes();
    }
}

/// Fetches the running build's notes on a worker thread, whatever installed it.
/// Does nothing when they are cached or already on the way.
pub fn fetch_notes() {
    let label = build_label();
    if read_notes().contains_key(&label) {
        return;
    }
    {
        let mut fetch = util::lock(&NOTES);
        if fetch.state == "loading" {
            return;
        }
        fetch.state = "loading";
        fetch.message.clear();
    }
    std::thread::spawn(move || {
        let (state_name, message) = match running_notes() {
            Ok(Some(notes)) => {
                store_notes(&label, notes);
                ("ready", String::new())
            }
            Ok(None) => ("none", String::new()),
            Err(message) => ("error", message),
        };
        let mut fetch = util::lock(&NOTES);
        fetch.state = state_name;
        fetch.message = message;
    });
}

/// None when GitHub has nothing published for this build.
fn running_notes() -> Result<Option<Notes>, String> {
    let api = format!("https://api.github.com/repos/{REPO}");
    let web = format!("https://github.com/{REPO}");
    let nightly = BUILD_CHANNEL == "nightly";
    let tag = if nightly {
        "nightly".to_string()
    } else {
        format!("v{}", env!("CARGO_PKG_VERSION"))
    };
    if let Some(body) = http_get(&format!("{api}/releases/tags/{tag}"))? {
        let release = parse_release(&body)?;
        // The rolling release describes only the newest nightly.
        if !nightly || release.commit == short_commit(BUILD_COMMIT) {
            return Ok((!release.notes.is_empty()).then(|| Notes {
                notes: release.notes,
                url: format!("{web}/releases/tag/{tag}"),
            }));
        }
    }
    if !nightly || BUILD_COMMIT == "unknown" {
        return Ok(None);
    }
    // An older nightly is described by the commit it was built from.
    let Some(body) = http_get(&format!("{api}/commits/{BUILD_COMMIT}"))? else {
        return Ok(None);
    };
    Ok(commit_notes(&body).map(|notes| Notes {
        notes,
        url: format!("{web}/commit/{BUILD_COMMIT}"),
    }))
}

fn commit_notes(body: &str) -> Option<String> {
    let value: Value = serde_json::from_str(body).ok()?;
    let message = release_notes(value["commit"]["message"].as_str()?);
    (!message.is_empty()).then(|| format!("## What changed\n\n{message}"))
}

/// Splits curl's output from the status code appended by `-w`.
fn split_status(out: &str) -> Option<(&str, u16)> {
    let (body, code) = out.rsplit_once('\n')?;
    Some((body, code.trim().parse().ok()?))
}

fn github_request_error(status: Option<u16>) -> String {
    match status {
        Some(403) => "GitHub refused the API request (HTTP 403). Its public API limit may be exhausted; try again later.".to_string(),
        Some(429) => "GitHub API rate limit reached. Try again later.".to_string(),
        _ => "Could not reach GitHub. Check your connection and try again.".to_string(),
    }
}

/// Ok(None) for a 404, which is an answer rather than a failure.
fn http_get(url: &str) -> Result<Option<String>, String> {
    let out = Command::new("curl")
        .args([
            "-sSL",
            "--max-time",
            "30",
            "-H",
            "Accept: application/vnd.github+json",
            "-A",
            "loaf-updater",
            "-w",
            "\n%{http_code}",
            url,
        ])
        .output()
        .map_err(|e| format!("Updates need curl: {e}"))?;
    let text = String::from_utf8_lossy(&out.stdout);
    match split_status(&text) {
        Some((body, 200)) if out.status.success() => Ok(Some(body.to_string())),
        Some((_, 404)) => Ok(None),
        Some((_, status)) => Err(github_request_error(Some(status))),
        None => Err(github_request_error(None)),
    }
}

/// Where the running build lives and whether it can be replaced in place.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Kind {
    /// A plain binary in a folder the user can write to.
    Standalone,
    /// An AppImage; $APPIMAGE points at the file being run.
    AppImage,
}

#[derive(Debug)]
struct Target {
    path: PathBuf,
    kind: Kind,
}

/// An install this updater must leave alone, and who manages it.
#[derive(Clone, Debug)]
struct Unsupported {
    /// "managed" for packaged installs, "source" for source builds.
    state: &'static str,
    manager: String,
    message: String,
}

static INSTALL: OnceLock<Result<Target, Unsupported>> = OnceLock::new();

/// Where this copy of Loaf lives. Decided once: it cannot change while running.
fn install() -> &'static Result<Target, Unsupported> {
    INSTALL.get_or_init(locate)
}

fn managed(manager: &str, message: String) -> Unsupported {
    Unsupported {
        state: "managed",
        manager: manager.to_string(),
        message,
    }
}

/// The package manager that owns this copy, and the command it uses to update.
fn package_owner(exe: &Path) -> Option<(&'static str, &'static str)> {
    let shown = exe.to_string_lossy().into_owned();
    let owned = |cmd: &str, args: &[&str]| {
        Command::new(cmd)
            .args(args)
            .arg(&shown)
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
    };
    if std::env::var_os("FLATPAK_ID").is_some() || Path::new("/.flatpak-info").exists() {
        return Some(("Flatpak", "flatpak update"));
    }
    if owned("pacman", &["-Qo"]) {
        return Some(("pacman", "sudo pacman -Syu"));
    }
    if owned("dpkg", &["-S"]) {
        return Some(("apt", "sudo apt upgrade"));
    }
    if owned("rpm", &["-qf"]) {
        return Some(("dnf", "sudo dnf upgrade"));
    }
    None
}

/// Err describes an install this updater leaves alone.
fn locate() -> Result<Target, Unsupported> {
    if let Some(path) = std::env::var_os("APPIMAGE").filter(|p| !p.is_empty()) {
        let path = PathBuf::from(path);
        let path = fs::canonicalize(&path).map_err(|e| Unsupported {
            state: "managed",
            manager: "AppImage".to_string(),
            message: format!(
                "Loaf could not find its AppImage at {}: {e}",
                path.display()
            ),
        })?;
        if !path.is_file() {
            return Err(managed(
                "AppImage",
                format!("{} is not a regular file.", path.display()),
            ));
        }
        let dir = path.parent().map(Path::to_path_buf).unwrap_or_default();
        if !writable(&dir) {
            return Err(managed(
                "your system",
                format!(
                    "{} is not writable, so Loaf can't replace this AppImage.",
                    dir.display()
                ),
            ));
        }
        return Ok(Target {
            path,
            kind: Kind::AppImage,
        });
    }
    let exe = std::env::current_exe().map_err(|e| Unsupported {
        state: "source",
        manager: String::new(),
        message: format!("Loaf could not find its own file: {e}"),
    })?;
    let exe = fs::canonicalize(&exe).unwrap_or(exe);
    if exe.starts_with("/nix/store") {
        return Err(managed(
            "Nix",
            "Loaf is managed by Nix. Update it through your Nix profile or flake.".to_string(),
        ));
    }
    if is_build_output(&exe) {
        return Err(Unsupported {
            state: "source",
            manager: String::new(),
            message: "This is a source build. Rebuild it from your checkout, or install a release to use in-app updates.".to_string(),
        });
    }
    if let Some((manager, command)) = package_owner(&exe) {
        return Err(managed(
            manager,
            format!("Loaf is managed by {manager}. Update it with `{command}`."),
        ));
    }
    let dir = exe.parent().map(Path::to_path_buf).unwrap_or_default();
    if !writable(&dir) {
        return Err(managed(
            "your system",
            format!(
                "{} is not writable, so Loaf can't replace itself here. Update it with your package manager.",
                dir.display()
            ),
        ));
    }
    Ok(Target {
        path: exe,
        kind: Kind::Standalone,
    })
}

fn is_build_output(exe: &Path) -> bool {
    let Some(profile) = exe.parent() else {
        return false;
    };
    let Some(target) = profile.parent() else {
        return false;
    };
    exe.file_name() == Some(std::ffi::OsStr::new("loaf"))
        && matches!(
            profile.file_name().and_then(std::ffi::OsStr::to_str),
            Some("debug" | "release")
        )
        && target.file_name() == Some(std::ffi::OsStr::new("target"))
}

fn writable(dir: &Path) -> bool {
    let Ok(c) = std::ffi::CString::new(dir.to_string_lossy().as_bytes()) else {
        return false;
    };
    // SAFETY: c is a valid, NUL-terminated path for the duration of the call.
    unsafe { libc::access(c.as_ptr(), libc::W_OK) == 0 }
}

struct Release {
    tag: String,
    commit: String,
    notes: String,
    assets: Vec<(String, String)>,
}

struct Outcome {
    state: String,
    message: String,
    remote: String,
    update_notes: String,
    update_url: String,
}

impl Outcome {
    fn new(state: &str, message: String) -> Self {
        Self {
            state: state.to_string(),
            message,
            remote: String::new(),
            update_notes: String::new(),
            update_url: String::new(),
        }
    }

    fn with_remote(mut self, remote: &str) -> Self {
        self.remote = remote.to_string();
        self
    }

    fn with_update_notes(mut self, notes: &str, url: &str) -> Self {
        self.update_notes = notes.to_string();
        self.update_url = url.to_string();
        self
    }
}

fn release_notes(body: &str) -> String {
    const MAX_CHARS: usize = 20_000;
    let mut kept = String::new();
    for line in body.lines() {
        if line.trim() == "---" && !kept.trim().is_empty() {
            break;
        }
        kept.push_str(line);
        kept.push('\n');
    }
    let trimmed = kept.trim();
    if trimmed.chars().count() <= MAX_CHARS {
        return trimmed.to_string();
    }
    let mut short: String = trimmed.chars().take(MAX_CHARS).collect();
    short.push('…');
    short
}

fn curl(url: &str) -> Result<String, String> {
    let out = Command::new("curl")
        .args([
            "-fsSL",
            "--max-time",
            "60",
            "-H",
            "Accept: application/vnd.github+json",
            "-A",
            "loaf-updater",
            "-w",
            "\n%{http_code}",
            url,
        ])
        .output()
        .map_err(|e| format!("Updates need curl: {e}"))?;
    let text = String::from_utf8_lossy(&out.stdout);
    match split_status(&text) {
        Some((body, 200)) if out.status.success() => Ok(body.to_string()),
        Some((_, status)) => Err(github_request_error(Some(status))),
        None => Err(github_request_error(None)),
    }
}

fn fetch_release(channel: &str) -> Result<Release, String> {
    let url = if channel == "nightly" {
        format!("https://api.github.com/repos/{REPO}/releases/tags/nightly")
    } else {
        format!("https://api.github.com/repos/{REPO}/releases/latest")
    };
    let body = curl(&url)?;
    parse_release(&body)
}

fn parse_release(body: &str) -> Result<Release, String> {
    let v: Value =
        serde_json::from_str(body).map_err(|_| "GitHub sent an unexpected reply.".to_string())?;
    let assets = v["assets"]
        .as_array()
        .map(|list| {
            list.iter()
                .filter_map(|a| {
                    Some((
                        a["name"].as_str()?.to_string(),
                        a["browser_download_url"].as_str()?.to_string(),
                    ))
                })
                .collect()
        })
        .unwrap_or_default();
    Ok(Release {
        tag: v["tag_name"].as_str().unwrap_or("").to_string(),
        commit: v["target_commitish"]
            .as_str()
            .unwrap_or("")
            .chars()
            .take(7)
            .collect(),
        notes: release_notes(v["body"].as_str().unwrap_or("")),
        assets,
    })
}

/// The release jobs for other CPUs publish their checksums separately.
fn sums_name(arch: &str) -> String {
    if arch == "x86_64" {
        "SHA256SUMS".to_string()
    } else {
        format!("SHA256SUMS-{arch}")
    }
}

/// Picks this install's asset for the channel and CPU.
fn wanted(kind: Kind, channel: &str, arch: &str, name: &str) -> bool {
    let nightly = channel == "nightly";
    match kind {
        Kind::Standalone => {
            if nightly {
                name == format!("loaf-nightly-linux-{arch}")
            } else {
                name.starts_with("loaf-v") && name.ends_with(&format!("-linux-{arch}"))
            }
        }
        Kind::AppImage => {
            name.starts_with("Loaf-")
                && name.ends_with(&format!("-{arch}.AppImage"))
                && nightly == name.contains("nightly")
        }
    }
}

pub(crate) fn parse_checksums(text: &str) -> HashMap<String, String> {
    text.lines()
        .filter_map(|line| {
            let mut parts = line.split_whitespace();
            let hash = parts.next()?;
            let name = parts.next()?.trim_start_matches('*');
            Some((name.to_string(), hash.to_lowercase()))
        })
        .collect()
}

pub(crate) fn sha256_of(path: &Path) -> Result<String, String> {
    let out = Command::new("sha256sum")
        .arg(path)
        .output()
        .map_err(|e| format!("Updates need sha256sum: {e}"))?;
    if !out.status.success() {
        return Err(format!("Could not read {}", path.display()));
    }
    let text = String::from_utf8_lossy(&out.stdout);
    text.split_whitespace()
        .next()
        .map(|h| h.to_lowercase())
        .ok_or_else(|| "sha256sum printed nothing".to_string())
}

/// Downloads to a temp file beside the target, verifies it, and swaps it in.
/// The previous binary is kept as `<path>.previous` for rollback.
fn install_file(target: &Target, url: &str, expected: &str) -> Result<(), String> {
    let dir = target.path.parent().ok_or("Loaf's folder is unknown")?;
    let tmp = dir.join(format!(".loaf-update-{}", std::process::id()));
    let fetched = Command::new("curl")
        .args(["-fsSL", "--max-time", "900", "-o"])
        .arg(&tmp)
        .arg(url)
        .status()
        .map_err(|e| format!("Updates need curl: {e}"))?;
    if !fetched.success() {
        let _ = fs::remove_file(&tmp);
        return Err("The download failed. Nothing was changed.".to_string());
    }
    let got = sha256_of(&tmp).inspect_err(|_| {
        let _ = fs::remove_file(&tmp);
    })?;
    if got != expected {
        let _ = fs::remove_file(&tmp);
        return Err("The download did not match SHA256SUMS. Nothing was changed.".to_string());
    }
    fs::set_permissions(&tmp, fs::Permissions::from_mode(0o755)).map_err(|e| e.to_string())?;
    // Only swap in a build that starts here. A raw binary can need system Qt
    // libraries this machine lacks; the current build is kept in that case.
    let runs = Command::new(&tmp)
        .arg("--version")
        .output()
        .map(|o| o.status.success() && String::from_utf8_lossy(&o.stdout).starts_with("loaf "))
        .unwrap_or(false);
    if !runs {
        let _ = fs::remove_file(&tmp);
        return Err("The new build would not start on this system (it may need libraries that are not installed). Nothing was changed.".to_string());
    }

    let previous = PathBuf::from(format!("{}.previous", target.path.display()));
    let _ = fs::remove_file(&previous);
    fs::rename(&target.path, &previous).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("Could not move the current copy aside: {e}")
    })?;
    if let Err(e) = fs::rename(&tmp, &target.path) {
        let _ = fs::rename(&previous, &target.path);
        let _ = fs::remove_file(&tmp);
        return Err(format!("Could not put the new copy in place: {e}"));
    }
    Ok(())
}

/// Runs one check, and installs if `apply` is set and an update exists.
fn run(apply: bool) -> Result<Outcome, String> {
    let channel = channel();
    let target = match install() {
        Ok(target) => target,
        Err(unsupported) => {
            return Ok(Outcome::new(unsupported.state, unsupported.message.clone()))
        }
    };
    let release = fetch_release(&channel)?;
    let arch = std::env::consts::ARCH;
    let (name, url) = release
        .assets
        .iter()
        .find(|(name, _)| wanted(target.kind, &channel, arch, name))
        .cloned()
        .ok_or_else(|| {
            format!(
                "Release {} has no {channel} build for this install.",
                release.tag
            )
        })?;
    let sums_file = sums_name(arch);
    let sums_url = release
        .assets
        .iter()
        .find(|(n, _)| *n == sums_file)
        .map(|(_, u)| u.clone())
        .ok_or_else(|| format!("The release has no {sums_file} file."))?;
    let sums = parse_checksums(&curl(&sums_url)?);
    let expected = sums
        .get(&name)
        .cloned()
        .ok_or_else(|| format!("SHA256SUMS does not list {name}."))?;

    let (remote, installed_label) = if channel == "nightly" {
        let label = nightly_label(&release.commit);
        (label.clone(), label)
    } else {
        let version = release.tag.strip_prefix('v').unwrap_or(&release.tag);
        (release.tag.clone(), version.to_string())
    };
    let local = sha256_of(&target.path)?;
    if local == expected {
        return Ok(Outcome::new(
            "uptodate",
            format!("You have the latest {remote}."),
        ));
    }
    let release_url = format!("https://github.com/{REPO}/releases/tag/{}", release.tag);
    if !apply {
        return Ok(Outcome::new("available", format!("{remote} is available."))
            .with_remote(&remote)
            .with_update_notes(&release.notes, &release_url));
    }
    set_state("downloading", &format!("Downloading {remote}…"));
    install_file(target, &url, &expected)?;
    // Kept now so the new build can show them without asking GitHub again.
    if !release.notes.is_empty() {
        store_notes(
            &installed_label,
            Notes {
                notes: release.notes.clone(),
                url: release_url.clone(),
            },
        );
    }
    Ok(Outcome::new(
        "ready",
        format!("Updated to {remote}. Restart Loaf to use it."),
    )
    .with_remote(&remote)
    .with_update_notes(&release.notes, &release_url))
}

/// Starts a check on a worker thread. With `apply`, a newer build is downloaded
/// and swapped in for the next launch. Ignored while a check is already running.
pub fn start(apply: bool) {
    if RUNNING
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return;
    }
    set_state("checking", "Checking for updates…");
    std::thread::spawn(move || {
        match run(apply) {
            Ok(outcome) => set_outcome(outcome),
            Err(message) => set_state("error", &message),
        }
        RUNNING.store(false, Ordering::SeqCst);
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_the_right_asset_per_channel_and_cpu() {
        let pick = |kind, channel, name| wanted(kind, channel, "x86_64", name);
        assert!(pick(
            Kind::Standalone,
            "nightly",
            "loaf-nightly-linux-x86_64"
        ));
        assert!(!pick(
            Kind::Standalone,
            "stable",
            "loaf-nightly-linux-x86_64"
        ));
        assert!(pick(Kind::Standalone, "stable", "loaf-v0.5.1-linux-x86_64"));
        assert!(pick(
            Kind::AppImage,
            "nightly",
            "Loaf-nightly-x86_64.AppImage"
        ));
        assert!(!pick(
            Kind::AppImage,
            "stable",
            "Loaf-nightly-x86_64.AppImage"
        ));
        assert!(pick(Kind::AppImage, "stable", "Loaf-0.5.1-x86_64.AppImage"));

        assert!(!wanted(
            Kind::Standalone,
            "nightly",
            "aarch64",
            "loaf-nightly-linux-x86_64"
        ));
        assert!(wanted(
            Kind::Standalone,
            "stable",
            "aarch64",
            "loaf-v0.5.1-linux-aarch64"
        ));
        assert!(wanted(
            Kind::AppImage,
            "nightly",
            "aarch64",
            "Loaf-nightly-aarch64.AppImage"
        ));
        assert_eq!(sums_name("x86_64"), "SHA256SUMS");
        assert_eq!(sums_name("aarch64"), "SHA256SUMS-aarch64");
    }

    #[test]
    fn labels_the_kind_of_build() {
        assert_eq!(build_kind(true, "nightly", Some("1")), "debug");
        assert_eq!(build_kind(false, "nightly", None), "nightly");
        assert_eq!(build_kind(false, "stable", Some("1")), "release");
        assert_eq!(build_kind(false, "stable", None), "local");
        assert_eq!(build_kind(false, "stable", Some("")), "local");
    }

    #[test]
    fn nightly_labels_ignore_hash_length() {
        assert_eq!(nightly_label("abcdef123456"), nightly_label("abcdef1"));
        assert_eq!(nightly_label("abcdef1"), "Nightly (abcdef1)");
        assert_eq!(nightly_label("unknown"), "Nightly latest");
    }

    #[test]
    fn only_cargo_output_binaries_are_classified_as_source_builds() {
        assert!(is_build_output(Path::new(
            "/home/user/loaf-fm/target/release/loaf"
        )));
        assert!(is_build_output(Path::new(
            "/home/user/loaf-fm/target/debug/loaf"
        )));
        assert!(!is_build_output(Path::new(
            "/home/user/target/portable/bin/loaf"
        )));
        assert!(!is_build_output(Path::new(
            "/home/user/loaf-fm/target/custom/loaf"
        )));
    }

    #[test]
    fn reads_http_replies_and_commit_messages() {
        assert_eq!(split_status("{\n}\n200"), Some(("{\n}", 200)));
        assert_eq!(split_status("\n404"), Some(("", 404)));
        assert_eq!(split_status(""), None);
        assert!(github_request_error(Some(403)).contains("limit may be exhausted"));
        assert!(github_request_error(Some(429)).contains("rate limit"));
        assert!(github_request_error(None).contains("connection"));
        assert_eq!(
            commit_notes(r#"{"commit":{"message":"Fix things"}}"#).as_deref(),
            Some("## What changed\n\nFix things")
        );
        assert_eq!(commit_notes("{}"), None);
    }

    #[test]
    fn only_a_first_run_skips_the_notes() {
        assert!(is_fresh_install(None, None));
        assert!(!is_fresh_install(None, Some("{}")));
        assert!(!is_fresh_install(Some("0.5.0"), None));
    }

    #[test]
    fn install_swaps_in_verified_file_and_keeps_previous() {
        // A tiny stand-in for a release build: it answers --version like Loaf does.
        const FAKE_BUILD: &[u8] = b"#!/bin/sh\necho \"loaf 9.9.9\"\n";
        let dir = std::env::temp_dir().join(format!("loaf-selfupdate-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let target_path = dir.join("loaf");
        fs::write(&target_path, b"old build").unwrap();
        let new_path = dir.join("new-download");
        fs::write(&new_path, FAKE_BUILD).unwrap();
        let url = format!("file://{}", new_path.display());
        let target = Target {
            path: target_path.clone(),
            kind: Kind::Standalone,
        };
        let good = sha256_of(&new_path).unwrap();

        // A build that does not start is refused and changes nothing.
        let broken = dir.join("broken");
        fs::write(&broken, b"not a program").unwrap();
        let broken_url = format!("file://{}", broken.display());
        assert!(install_file(&target, &broken_url, &sha256_of(&broken).unwrap()).is_err());
        assert_eq!(fs::read(&target_path).unwrap(), b"old build");

        // A checksum mismatch changes nothing.
        assert!(install_file(&target, &url, &"0".repeat(64)).is_err());
        assert_eq!(fs::read(&target_path).unwrap(), b"old build");
        assert!(!dir
            .join(".loaf-update-".to_string() + &std::process::id().to_string())
            .exists());

        // A verified download replaces the binary and keeps the old one.
        install_file(&target, &url, &good).unwrap();
        assert_eq!(fs::read(&target_path).unwrap(), FAKE_BUILD);
        assert_eq!(
            fs::read(format!("{}.previous", target_path.display())).unwrap(),
            b"old build"
        );
        let mode = fs::metadata(&target_path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o755);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_sha256sums() {
        let sums =
            parse_checksums("ABCD  loaf-v0.5.1-linux-x86_64\n1234 *Loaf-0.5.1-x86_64.AppImage\n");
        assert_eq!(
            sums.get("loaf-v0.5.1-linux-x86_64").map(String::as_str),
            Some("abcd")
        );
        assert_eq!(
            sums.get("Loaf-0.5.1-x86_64.AppImage").map(String::as_str),
            Some("1234")
        );
    }

    #[test]
    fn keeps_changes_and_drops_install_instructions() {
        assert_eq!(
            release_notes("## What changed\n\nFixed things."),
            "## What changed\n\nFixed things."
        );
        assert_eq!(
            release_notes(
                "## What changed\n\nFixed things.\n\n---\n\n## Install this nightly\n\nLong list."
            ),
            "## What changed\n\nFixed things."
        );
        assert_eq!(release_notes(""), "");
        assert_eq!(release_notes("---\nTop"), "---\nTop");
    }

    #[test]
    fn parses_release_notes_from_github() {
        let release = parse_release(
            "{\"tag_name\":\"v0.5.4\",\"target_commitish\":\"abcdef1234\",\"body\":\"## What changed\\n\\nFaster listings.\",\"assets\":[]}",
        )
        .unwrap();
        assert_eq!(release.tag, "v0.5.4");
        assert_eq!(release.commit, "abcdef1");
        assert_eq!(release.notes, "## What changed\n\nFaster listings.");
    }

    #[test]
    fn reads_status_files_from_before_release_notes() {
        let old = r#"{"state":"ready","message":"Updated.","channel":"stable","label":"0.5.0","remote":"","manager":"","updated_at":1}"#;
        let status: Status = serde_json::from_str(old).unwrap();
        assert_eq!(status.state, "ready");
        assert_eq!(status.notes, "");
        assert_eq!(status.notes_version, "");
        assert_eq!(status.update_notes, "");
        assert_eq!(status.update_url, "");
    }
}
