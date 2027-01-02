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
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

use std::time::{SystemTime, UNIX_EPOCH};

use quick_xml::events::Event;
use quick_xml::Reader;
use serde::{Deserialize, Serialize};

use crate::{state, util};

const REPO: &str = "m-uvex/loaf";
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
/// Epoch second before which GitHub told us not to ask again.
const RATE_LIMIT_KEY: &str = "githubBlockedUntil";
static RUNNING: AtomicBool = AtomicBool::new(false);
static REQUEST_COUNT: AtomicU64 = AtomicU64::new(0);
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
    let tag = if BUILD_CHANNEL == "nightly" {
        "nightly".to_string()
    } else {
        format!("v{}", env!("CARGO_PKG_VERSION"))
    };
    let releases = fetch_releases()?;
    Ok(releases
        .into_iter()
        .find(|release| {
            release.tag == tag
                && (BUILD_CHANNEL != "nightly" || release.commit == short_commit(BUILD_COMMIT))
        })
        .filter(|release| !release.notes.is_empty())
        .map(|release| Notes {
            notes: release.notes,
            url: release.url,
        }))
}

/// Splits curl's output from the status code appended by `-w`.
fn split_status(out: &str) -> Option<(&str, u16)> {
    let (body, code) = out.rsplit_once('\n')?;
    Some((body, code.trim().parse().ok()?))
}

/// Last value of a response header, ignoring case; a redirect adds its own copy.
fn header_value(headers: &str, name: &str) -> Option<String> {
    headers.lines().rev().find_map(|line| {
        let (key, value) = line.split_once(':')?;
        key.trim()
            .eq_ignore_ascii_case(name)
            .then(|| value.trim().to_string())
    })
}

/// When a rate-limited reply says the limit lifts, as an epoch second.
fn rate_limit_reset(status: u16, headers: &str, now_secs: u64) -> Option<u64> {
    if status != 403 && status != 429 {
        return None;
    }
    if let Some(wait) = header_value(headers, "retry-after").and_then(|v| v.parse::<u64>().ok()) {
        return Some(now_secs + wait.max(1));
    }
    let exhausted = header_value(headers, "x-ratelimit-remaining").as_deref() == Some("0");
    if !exhausted && status != 429 {
        return None;
    }
    let reset = header_value(headers, "x-ratelimit-reset").and_then(|v| v.parse::<u64>().ok());
    Some(reset.map_or(now_secs + 60, |at| at.max(now_secs + 1)))
}

fn wait_words(reset: u64, now_secs: u64) -> String {
    let minutes = reset.saturating_sub(now_secs).div_ceil(60).max(1);
    if minutes == 1 {
        "1 minute".to_string()
    } else {
        format!("{minutes} minutes")
    }
}

fn rate_limit_message(reset: u64, now_secs: u64) -> String {
    format!(
        "GitHub rate limit reached. Try again in {}.",
        wait_words(reset, now_secs)
    )
}

fn github_request_error(status: Option<u16>) -> String {
    match status {
        Some(403) => "GitHub refused the request (HTTP 403). Try again later.".to_string(),
        Some(429) => "GitHub rate limit reached. Try again later.".to_string(),
        Some(404) => {
            "The GitHub release or one of its assets was not found (HTTP 404).".to_string()
        }
        _ => "Could not reach GitHub. Check your connection and try again.".to_string(),
    }
}

/// When a reply says the limit is hit, its reset time is stored so later
/// checks wait instead of asking again, and the message says how long.
fn fetch_text(url: &str, accept: &str) -> Result<String, String> {
    let now_secs = now();
    let blocked = state::get(RATE_LIMIT_KEY).and_then(|v| v.parse::<u64>().ok());
    if let Some(until) = blocked.filter(|until| *until > now_secs) {
        return Err(rate_limit_message(until, now_secs));
    }
    let headers_file = std::env::temp_dir().join(format!(
        "loaf-http-{}-{}.hdr",
        std::process::id(),
        REQUEST_COUNT.fetch_add(1, Ordering::Relaxed)
    ));
    let out = Command::new("curl")
        .args([
            "-sSL",
            "--max-time",
            "60",
            "-H",
            &format!("Accept: {accept}"),
            "-A",
            "loaf-updater",
            "-D",
        ])
        .arg(&headers_file)
        .args(["-w", "\n%{http_code}", url])
        .output()
        .map_err(|e| format!("Updates need curl: {e}"))?;
    let headers = fs::read_to_string(&headers_file).unwrap_or_default();
    let _ = fs::remove_file(&headers_file);
    let text = String::from_utf8_lossy(&out.stdout);
    let Some((body, status)) = split_status(&text) else {
        return Err(github_request_error(None));
    };
    if let Some(reset) = rate_limit_reset(status, &headers, now()) {
        state::set(RATE_LIMIT_KEY, &reset.to_string());
        return Err(rate_limit_message(reset, now()));
    }
    match (status, out.status.success()) {
        (200, true) => Ok(body.to_string()),
        (200, false) => Err(github_request_error(None)),
        (status, _) => Err(github_request_error(Some(status))),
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

fn installer_command(channel: &str) -> String {
    let base = format!("curl -sSL https://raw.githubusercontent.com/{REPO}/main/install.sh | bash");
    if channel == "nightly" {
        format!("{base} -s -- --nightly")
    } else {
        base
    }
}

/// The package manager that owns this copy, and the command that updates it.
fn package_owner(exe: &Path) -> Option<(&'static str, String)> {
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
        return Some(("Flatpak", "flatpak update".to_string()));
    }
    // The GitHub packages are in no repository, so only the installer
    // updates them. AUR packages are named loaf-fm*.
    let installer = installer_command(BUILD_CHANNEL);
    let pacman_name = Command::new("pacman")
        .arg("-Qoq")
        .arg(&shown)
        .output()
        .ok()
        .filter(|o| o.status.success());
    if let Some(name) = pacman_name {
        let aur = String::from_utf8_lossy(&name.stdout).starts_with("loaf-fm");
        let command = if aur {
            "yay -Syu".to_string()
        } else {
            installer
        };
        return Some(("pacman", command));
    }
    if owned("dpkg", &["-S"]) {
        return Some(("apt", installer));
    }
    if owned("rpm", &["-qf"]) {
        return Some(("dnf", installer));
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
    url: String,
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

#[derive(Default)]
struct AtomEntry {
    title: String,
    content: String,
    url: String,
}

#[derive(Clone, Copy)]
enum AtomField {
    Title,
    Content,
}

fn parse_atom_feed(xml: &str) -> Result<Vec<Release>, String> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);
    let mut entries = Vec::new();
    let mut entry: Option<AtomEntry> = None;
    let mut field: Option<AtomField> = None;
    let mut text = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(event)) => {
                let name = event.local_name();
                match name.as_ref() {
                    b"entry" => entry = Some(AtomEntry::default()),
                    b"title" if entry.is_some() => {
                        field = Some(AtomField::Title);
                        text.clear();
                    }
                    b"content" if entry.is_some() => {
                        field = Some(AtomField::Content);
                        text.clear();
                    }
                    b"link" if entry.is_some() => {
                        if let Some(href) = event
                            .attributes()
                            .flatten()
                            .find(|attribute| attribute.key.local_name().as_ref() == b"href")
                            .and_then(|attribute| {
                                attribute.decode_and_unescape_value(reader.decoder()).ok()
                            })
                        {
                            if let Some(entry) = entry.as_mut() {
                                entry.url = href.into_owned();
                            }
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Empty(event))
                if event.local_name().as_ref() == b"link" && entry.is_some() =>
            {
                if let Some(href) = event
                    .attributes()
                    .flatten()
                    .find(|attribute| attribute.key.local_name().as_ref() == b"href")
                    .and_then(|attribute| {
                        attribute.decode_and_unescape_value(reader.decoder()).ok()
                    })
                {
                    if let Some(entry) = entry.as_mut() {
                        entry.url = href.into_owned();
                    }
                }
            }
            Ok(Event::Text(event)) if field.is_some() => {
                let decoded = event
                    .decode()
                    .map_err(|error| format!("Invalid GitHub release feed: {error}"))?;
                let unescaped = quick_xml::escape::unescape(&decoded)
                    .map_err(|error| format!("Invalid GitHub release feed: {error}"))?;
                text.push_str(&unescaped);
            }
            Ok(Event::CData(event)) if field.is_some() => {
                text.push_str(
                    &event
                        .decode()
                        .map_err(|error| format!("Invalid GitHub release feed: {error}"))?,
                );
            }
            Ok(Event::GeneralRef(event)) if field.is_some() => {
                let reference = event
                    .decode()
                    .map_err(|error| format!("Invalid GitHub release feed: {error}"))?;
                if let Some(character) = quick_xml::escape::resolve_xml_entity(&reference)
                    .and_then(|entity| entity.chars().next())
                    .or_else(|| event.resolve_char_ref().ok().flatten())
                {
                    text.push(character);
                } else {
                    return Err("GitHub release feed contains an unsupported entity.".to_string());
                }
            }
            Ok(Event::End(event)) => match event.local_name().as_ref() {
                b"title" if matches!(field, Some(AtomField::Title)) => {
                    if let Some(entry) = entry.as_mut() {
                        entry.title = std::mem::take(&mut text);
                    }
                    field = None;
                }
                b"content" if matches!(field, Some(AtomField::Content)) => {
                    if let Some(entry) = entry.as_mut() {
                        entry.content = std::mem::take(&mut text);
                    }
                    field = None;
                }
                b"entry" => {
                    if let Some(entry) = entry.take() {
                        entries.push(entry);
                    }
                }
                _ => {}
            },
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(error) => return Err(format!("Invalid GitHub release feed: {error}")),
        }
    }

    Ok(entries
        .into_iter()
        .filter_map(|entry| {
            let prefix = format!("https://github.com/{REPO}/releases/tag/");
            let tag = entry.url.strip_prefix(&prefix)?;
            let is_nightly = tag == "nightly";
            let is_stable = tag.starts_with('v')
                && tag[1..]
                    .chars()
                    .all(|character| character.is_ascii_digit() || character == '.')
                && tag[1..].contains('.');
            if !is_nightly && !is_stable {
                return None;
            }
            let commit = if is_nightly {
                entry
                    .title
                    .split_once('(')
                    .and_then(|(_, suffix)| suffix.split_once(')'))
                    .map(|(commit, _)| short_commit(commit))
                    .unwrap_or_default()
            } else {
                String::new()
            };
            let notes = release_notes(&html_to_markdown(&entry.content));
            Some(Release {
                tag: tag.to_string(),
                commit,
                notes,
                url: entry.url,
            })
        })
        .collect())
}

fn fetch_releases() -> Result<Vec<Release>, String> {
    let url = format!("https://github.com/{REPO}/releases.atom");
    let body = fetch_text(&url, "application/atom+xml")?;
    parse_atom_feed(&body)
}

fn tag_from_url(url: &str) -> Option<&str> {
    url.trim()
        .strip_prefix(&format!("https://github.com/{REPO}/releases/tag/"))
        .filter(|tag| version_numbers(tag).is_some() || tag.starts_with('v'))
}

/// The feed also lists tags whose release is still a draft, and is ordered by
/// edit time. The releases/latest redirect has neither problem.
fn latest_stable_tag() -> Result<String, String> {
    let url = format!("https://github.com/{REPO}/releases/latest");
    let out = Command::new("curl")
        .args(["-sSLf", "--max-time", "60", "-A", "loaf-updater"])
        .args(["-o", "/dev/null", "-w", "%{url_effective}", &url])
        .output()
        .map_err(|e| format!("Updates need curl: {e}"))?;
    let landed = String::from_utf8_lossy(&out.stdout);
    tag_from_url(&landed)
        .filter(|_| out.status.success())
        .map(str::to_string)
        .ok_or_else(|| github_request_error(None))
}

fn fetch_release(channel: &str) -> Result<Release, String> {
    let tag = if channel == "nightly" {
        "nightly".to_string()
    } else {
        latest_stable_tag()?
    };
    let found = fetch_releases()?
        .into_iter()
        .find(|release| release.tag == tag);
    match found {
        Some(release) => Ok(release),
        // An old release can drop out of the feed; only its notes are lost.
        None if channel != "nightly" => Ok(Release {
            url: format!("https://github.com/{REPO}/releases/tag/{tag}"),
            tag,
            commit: String::new(),
            notes: String::new(),
        }),
        None => Err("No nightly release was found in the GitHub release feed.".to_string()),
    }
}

fn html_to_markdown(html: &str) -> String {
    let mut output = String::new();
    let mut remaining = html;
    let mut in_pre = false;
    let mut link = None::<String>;

    while !remaining.is_empty() {
        if let Some(open) = remaining.find('<') {
            output.push_str(&decode_html_entities(&remaining[..open]));
            remaining = &remaining[open + 1..];
            let Some(close) = remaining.find('>') else {
                break;
            };
            let raw_tag = remaining[..close].trim();
            remaining = &remaining[close + 1..];
            let closing = raw_tag.starts_with('/');
            let tag = raw_tag
                .trim_start_matches('/')
                .split(|character: char| character.is_ascii_whitespace() || character == '/')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();

            match (tag.as_str(), closing) {
                ("h1" | "h2" | "h3" | "h4" | "h5" | "h6", false) => {
                    output.push_str("\n\n");
                    output.push_str(&"#".repeat(tag[1..].parse().unwrap_or(2)));
                    output.push(' ');
                }
                ("h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "p" | "div" | "blockquote", true) => {
                    output.push_str("\n\n")
                }
                ("br", _) => output.push('\n'),
                ("hr", _) => output.push_str("\n\n---\n\n"),
                ("ul" | "ol", _) => output.push('\n'),
                ("li", false) => output.push_str("\n- "),
                ("li", true) => output.push('\n'),
                ("strong" | "b", false) => output.push_str("**"),
                ("strong" | "b", true) => output.push_str("**"),
                ("em" | "i", false) => output.push('*'),
                ("em" | "i", true) => output.push('*'),
                ("pre", false) => {
                    in_pre = true;
                    output.push_str("\n```\n");
                }
                ("pre", true) => {
                    in_pre = false;
                    output.push_str("\n```\n");
                }
                ("code", false) if !in_pre => output.push('`'),
                ("code", true) if !in_pre => output.push('`'),
                ("a", false) => {
                    if let Some(href) = html_attribute(raw_tag, "href") {
                        if !href.contains("user-images.githubusercontent.com") {
                            output.push('[');
                            link = Some(href);
                        }
                    }
                }
                ("a", true) => {
                    if let Some(href) = link.take() {
                        output.push_str("](");
                        output.push_str(&href);
                        output.push(')');
                    }
                }
                ("img", false) => {
                    if let Some(src) = html_attribute(raw_tag, "src") {
                        if !src.contains("user-images.githubusercontent.com") {
                            let alt = html_attribute(raw_tag, "alt").unwrap_or_default();
                            output.push_str("![");
                            output.push_str(&alt);
                            output.push_str("](");
                            output.push_str(&src);
                            output.push(')');
                        }
                    }
                }
                _ => {}
            }
        } else {
            output.push_str(&decode_html_entities(remaining));
            break;
        }
    }

    let mut normalized = String::new();
    let mut newlines = 0;
    for character in output.trim().chars() {
        if character == '\n' {
            newlines += 1;
            if newlines <= 2 {
                normalized.push(character);
            }
        } else {
            newlines = 0;
            normalized.push(character);
        }
    }
    normalized
}

fn html_attribute(tag: &str, name: &str) -> Option<String> {
    let name_start = tag.find(name)?;
    let rest = tag[name_start + name.len()..].trim_start();
    let rest = rest.strip_prefix('=')?.trim_start();
    let quote = rest.chars().next()?;
    if quote == '"' || quote == '\'' {
        let value = &rest[1..];
        let end = value.find(quote)?;
        Some(decode_html_entities(&value[..end]))
    } else {
        Some(
            rest.split_ascii_whitespace()
                .next()?
                .trim_end_matches('/')
                .to_string(),
        )
    }
}

fn decode_html_entities(text: &str) -> String {
    let mut output = String::with_capacity(text.len());
    let mut remaining = text;
    while let Some(start) = remaining.find('&') {
        output.push_str(&remaining[..start]);
        remaining = &remaining[start..];
        let Some(end) = remaining.find(';') else {
            output.push_str(remaining);
            return output;
        };
        let entity = &remaining[1..end];
        let decoded = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" | "#39" => Some('\''),
            "nbsp" => Some(' '),
            _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                u32::from_str_radix(&entity[2..], 16)
                    .ok()
                    .and_then(char::from_u32)
            }
            _ if entity.starts_with('#') => {
                entity[1..].parse::<u32>().ok().and_then(char::from_u32)
            }
            _ => None,
        };
        if let Some(character) = decoded {
            output.push(character);
        } else {
            output.push_str(&remaining[..=end]);
        }
        remaining = &remaining[end + 1..];
    }
    output.push_str(remaining);
    output
}

/// The release jobs for other CPUs publish their checksums separately.
fn sums_name(arch: &str) -> String {
    if arch == "x86_64" {
        "SHA256SUMS".to_string()
    } else {
        format!("SHA256SUMS-{arch}")
    }
}

fn asset_name(kind: Kind, channel: &str, arch: &str, tag: &str) -> String {
    let release = if channel == "nightly" { "nightly" } else { tag };
    match kind {
        Kind::Standalone => {
            if channel == "nightly" {
                format!("loaf-nightly-linux-{arch}")
            } else {
                format!("loaf-{release}-linux-{arch}")
            }
        }
        Kind::AppImage => format!("Loaf-{release}-{arch}.AppImage"),
    }
}

fn release_asset_url(tag: &str, name: &str) -> String {
    format!("https://github.com/{REPO}/releases/download/{tag}/{name}")
}

/// Picks this install's asset for the channel and CPU.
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

/// "v0.5.3" or "0.5.3" as numbers that order correctly.
fn version_numbers(version: &str) -> Option<[u64; 3]> {
    let mut parts = version.trim().trim_start_matches('v').split('.');
    let mut numbers = [0; 3];
    for (index, number) in numbers.iter_mut().enumerate() {
        match parts.next() {
            Some(part) => *number = part.parse().ok()?,
            None if index > 0 => break,
            None => return None,
        }
    }
    parts.next().is_none().then_some(numbers)
}

/// A stable build is only offered a stable release with a higher version, since
/// a local build's hash never matches the published one. Moving between
/// channels is the user's own choice and is left to the hash comparison.
fn is_not_newer(channel: &str, build_channel: &str, tag: &str, current: &str) -> bool {
    channel == "stable"
        && build_channel == "stable"
        && matches!(
            (version_numbers(tag), version_numbers(current)),
            (Some(remote), Some(local)) if remote <= local
        )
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
    let current = env!("CARGO_PKG_VERSION");
    if is_not_newer(&channel, BUILD_CHANNEL, &release.tag, current) {
        return Ok(Outcome::new(
            "uptodate",
            format!("You have the latest version ({current})."),
        ));
    }
    let arch = std::env::consts::ARCH;
    let name = asset_name(target.kind, &channel, arch, &release.tag);
    let url = release_asset_url(&release.tag, &name);
    let sums_file = sums_name(arch);
    let sums_url = release_asset_url(&release.tag, &sums_file);
    let sums_text = fetch_text(&sums_url, "text/plain")?;
    let sums = parse_checksums(&sums_text);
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
    let release_url = release.url;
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
        assert_eq!(
            asset_name(Kind::Standalone, "nightly", "x86_64", "nightly"),
            "loaf-nightly-linux-x86_64"
        );
        assert_eq!(
            asset_name(Kind::Standalone, "stable", "x86_64", "v0.5.1"),
            "loaf-v0.5.1-linux-x86_64"
        );
        assert_eq!(
            asset_name(Kind::AppImage, "nightly", "x86_64", "nightly"),
            "Loaf-nightly-x86_64.AppImage"
        );
        assert_eq!(
            asset_name(Kind::AppImage, "stable", "x86_64", "v0.5.1"),
            "Loaf-v0.5.1-x86_64.AppImage"
        );
        assert_eq!(
            asset_name(Kind::Standalone, "stable", "aarch64", "v0.5.1"),
            "loaf-v0.5.1-linux-aarch64"
        );
        assert_eq!(
            asset_name(Kind::AppImage, "nightly", "aarch64", "nightly"),
            "Loaf-nightly-aarch64.AppImage"
        );
        assert_eq!(
            release_asset_url("v0.5.1", "SHA256SUMS"),
            format!("https://github.com/{REPO}/releases/download/v0.5.1/SHA256SUMS")
        );
        assert_eq!(sums_name("x86_64"), "SHA256SUMS");
        assert_eq!(sums_name("aarch64"), "SHA256SUMS-aarch64");
    }

    #[test]
    fn reads_the_tag_from_the_latest_redirect() {
        let url = "https://github.com/m-uvex/loaf/releases/tag/v0.6.0";
        assert_eq!(tag_from_url(url), Some("v0.6.0"));
        assert_eq!(
            tag_from_url("https://github.com/m-uvex/loaf/releases"),
            None
        );
    }

    #[test]
    fn parses_release_atom_feed_and_selects_release_channels() {
        assert_eq!(
            html_to_markdown("<h2>What changed</h2><p>Fixed &amp; improved.</p><hr/>"),
            "## What changed\n\nFixed & improved.\n\n---"
        );
        assert_eq!(
            html_to_markdown(
                r#"<a href="https://private-user-images.githubusercontent.com/image?jwt=expired"><img src="https://private-user-images.githubusercontent.com/image?jwt=expired" alt="Screenshot"></a>"#
            ),
            ""
        );
        let feed = r#"<?xml version="1.0"?>
            <feed xmlns="http://www.w3.org/2005/Atom">
              <entry>
                <link rel="alternate" href="https://github.com/m-uvex/loaf/releases/tag/v0.5.4-rc1"/>
                <title>Loaf v0.5.4-rc1</title>
                <content type="html">&lt;p&gt;Pre-release&lt;/p&gt;</content>
              </entry>
              <entry>
                <link rel="alternate" href="https://github.com/m-uvex/loaf/releases/tag/nightly"/>
                <title>Loaf Nightly (abcdef123456)</title>
                <content type="html">&lt;h2&gt;What changed&lt;/h2&gt;&lt;p&gt;Fixed &amp;amp; improved.&lt;/p&gt;&lt;hr/&gt;&lt;h2&gt;Install&lt;/h2&gt;</content>
              </entry>
              <entry>
                <link rel="alternate" href="https://github.com/m-uvex/loaf/releases/tag/v0.5.3"/>
                <title>Loaf v0.5.3</title>
                <content type="html">&lt;h1&gt;Loaf 0.5.3&lt;/h1&gt;&lt;p&gt;Stable notes.&lt;/p&gt;</content>
              </entry>
            </feed>"#;
        let releases = parse_atom_feed(feed).unwrap();
        assert_eq!(releases.len(), 2);

        let nightly = releases
            .iter()
            .find(|release| release.tag == "nightly")
            .unwrap();
        assert_eq!(nightly.commit, "abcdef1");
        assert_eq!(nightly.notes, "## What changed\n\nFixed & improved.");

        let stable = releases
            .iter()
            .find(|release| release.tag == "v0.5.3")
            .unwrap();
        assert_eq!(stable.notes, "# Loaf 0.5.3\n\nStable notes.");
    }

    #[test]
    fn reads_http_replies_and_github_errors() {
        assert_eq!(split_status("{\n}\n200"), Some(("{\n}", 200)));
        assert_eq!(split_status("\n404"), Some(("", 404)));
        assert_eq!(split_status(""), None);
        assert!(github_request_error(Some(403)).contains("HTTP 403"));
        assert!(github_request_error(Some(429)).contains("rate limit"));
        assert!(github_request_error(Some(404)).contains("not found"));
        assert!(github_request_error(None).contains("connection"));
    }

    #[test]
    fn reads_rate_limit_headers_and_waits() {
        let exhausted = "HTTP/2 403\r\nX-RateLimit-Limit: 60\r\nX-RateLimit-Remaining: 0\r\nX-RateLimit-Reset: 1000\r\n\r\n";
        assert_eq!(
            header_value(exhausted, "x-ratelimit-remaining").as_deref(),
            Some("0")
        );
        assert_eq!(rate_limit_reset(403, exhausted, 940), Some(1000));
        assert_eq!(rate_limit_reset(403, exhausted, 2000), Some(2001));
        assert_eq!(rate_limit_reset(200, exhausted, 940), None);
        let retry = "HTTP/2 429\r\nretry-after: 30\r\n\r\n";
        assert_eq!(rate_limit_reset(429, retry, 100), Some(130));
        assert_eq!(rate_limit_reset(403, "HTTP/2 403\r\n\r\n", 100), None);
        assert_eq!(rate_limit_reset(429, "HTTP/2 429\r\n\r\n", 100), Some(160));
        assert_eq!(
            rate_limit_message(1000, 940),
            "GitHub rate limit reached. Try again in 1 minute."
        );
        assert_eq!(
            rate_limit_message(1181, 940),
            "GitHub rate limit reached. Try again in 5 minutes."
        );
    }

    #[test]
    fn a_stable_build_is_never_offered_an_older_or_equal_release() {
        assert!(is_not_newer("stable", "stable", "v0.5.3", "0.6.0"));
        assert!(is_not_newer("stable", "stable", "v0.6.0", "0.6.0"));
        assert!(!is_not_newer("stable", "stable", "v0.10.0", "0.9.1"));
        assert!(!is_not_newer("stable", "stable", "v0.6.1", "0.6.0"));
        assert!(!is_not_newer("stable", "nightly", "v0.6.0", "0.6.0"));
        assert!(!is_not_newer("nightly", "stable", "nightly", "0.6.0"));
        assert_eq!(version_numbers("v0.6"), Some([0, 6, 0]));
        assert_eq!(version_numbers("nightly"), None);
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
