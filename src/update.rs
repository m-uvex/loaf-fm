//! Source-preserving updater validation, detached helper launch, and status monitoring.

use crate::util;
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

pub const MAX_STATUS_BYTES: u64 = 256 * 1024;
const MAX_LOG_TAIL_BYTES: u64 = 8 * 1024;
const DETACH_TIMEOUT: Duration = Duration::from_secs(10);
const POLL_INTERVAL: Duration = Duration::from_millis(120);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum UpdateChannel {
    Release,
    Main,
}

impl UpdateChannel {
    pub fn as_str(self) -> &'static str {
        match self {
            UpdateChannel::Release => "release",
            UpdateChannel::Main => "main",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct BackupInfo {
    pub source_root: Option<String>,
    pub stash_oid: Option<String>,
    pub stash_marker: Option<String>,
    pub journal_path: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StatusRecord {
    pub state: String,
    pub channel: String,
    pub stage: String,
    pub message: String,
    pub conflicts: Vec<String>,
    pub backup: Option<BackupInfo>,
    pub operation_id: String,
    pub pid: Option<u32>,
    pub pid_start_ticks: Option<u64>,
    pub target_commit: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SourceIdentity {
    pub source_root: PathBuf,
    pub launcher_dir: PathBuf,
    pub status_path: PathBuf,
    pub log_path: PathBuf,
    pub update_helper: PathBuf,
    pub python_bin: PathBuf,
    pub git_bin: PathBuf,
    pub cargo_bin: PathBuf,
    pub git_common_dir: PathBuf,
    pub journal_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UpdateSnapshot {
    pub supported: bool,
    pub busy: bool,
    pub status: String,
    pub details_json: String,
}

type UpdateListener = Arc<dyn Fn(&UpdateSnapshot, Option<(bool, String)>) + Send + Sync>;

struct ManagerState {
    snapshot: UpdateSnapshot,
    monitoring: bool,
    generation: u64,
    listener: Option<UpdateListener>,
}

pub struct UpdateManager {
    identity: OnceLock<Result<SourceIdentity, String>>,
    state: Mutex<ManagerState>,
}

impl Default for UpdateManager {
    fn default() -> Self {
        Self::new()
    }
}

impl UpdateManager {
    pub fn new() -> Self {
        Self {
            identity: OnceLock::new(),
            state: Mutex::new(ManagerState {
                snapshot: UpdateSnapshot {
                    supported: false,
                    busy: false,
                    status: String::new(),
                    details_json: "{}".to_string(),
                },
                monitoring: false,
                generation: 0,
                listener: None,
            }),
        }
    }

    pub fn set_listener(&self, listener: Option<UpdateListener>) {
        let mut guard = util::lock(&self.state);
        guard.listener = listener;
    }

    pub fn snapshot(&self) -> UpdateSnapshot {
        util::lock(&self.state).snapshot.clone()
    }

    fn notify(
        &self,
        listener: Option<UpdateListener>,
        snapshot: &UpdateSnapshot,
        toast: Option<(bool, String)>,
    ) {
        if let Some(cb) = listener {
            cb(snapshot, toast);
        }
    }

    fn publish_if_generation(&self, expected_gen: u64, snapshot: UpdateSnapshot) {
        let listener = {
            let mut guard = util::lock(&self.state);
            if guard.generation != expected_gen {
                return;
            }
            guard.snapshot = snapshot.clone();
            guard.listener.clone()
        };
        self.notify(listener, &snapshot, None);
    }

    fn finish_if_generation(&self, expected_gen: u64, snapshot: UpdateSnapshot, ok: bool) {
        let listener = {
            let mut guard = util::lock(&self.state);
            if guard.generation != expected_gen {
                return;
            }
            guard.snapshot = snapshot.clone();
            guard.monitoring = false;
            guard.listener.clone()
        };
        self.notify(listener, &snapshot, Some((ok, snapshot.status.clone())));
    }

    pub fn refresh_with<FInspect, FMonitor>(&self, inspect_fn: FInspect, monitor_fn: FMonitor)
    where
        FInspect: FnOnce() -> (UpdateSnapshot, Option<StatusRecord>),
        FMonitor: FnOnce(u32, u64, &dyn Fn(&UpdateSnapshot)) -> (UpdateSnapshot, bool),
    {
        let (seen_gen, active_snap, listener) = {
            let guard = util::lock(&self.state);
            if guard.monitoring {
                (None, Some(guard.snapshot.clone()), guard.listener.clone())
            } else {
                (Some(guard.generation), None, None)
            }
        };
        let Some(seen_gen) = seen_gen else {
            if let Some(snap) = active_snap {
                self.notify(listener, &snap, None);
            }
            return;
        };

        let (snap, active_rec) = inspect_fn();

        let (publish_snap, listener, monitor_target) = {
            let mut guard = util::lock(&self.state);
            if guard.monitoring || guard.generation != seen_gen {
                return;
            }
            if let Some(rec) = active_rec {
                if let (Some(pid), Some(ticks)) = (rec.pid, rec.pid_start_ticks) {
                    guard.monitoring = true;
                    guard.generation = guard.generation.wrapping_add(1);
                    guard.snapshot = snap.clone();
                    (
                        snap,
                        guard.listener.clone(),
                        Some((guard.generation, pid, ticks)),
                    )
                } else {
                    guard.generation = guard.generation.wrapping_add(1);
                    guard.snapshot = snap.clone();
                    (snap, guard.listener.clone(), None)
                }
            } else {
                guard.generation = guard.generation.wrapping_add(1);
                guard.snapshot = snap.clone();
                (snap, guard.listener.clone(), None)
            }
        };

        self.notify(listener, &publish_snap, None);

        if let Some((mon_gen, pid, ticks)) = monitor_target {
            let (final_snap, ok) = monitor_fn(pid, ticks, &|progress| {
                self.publish_if_generation(mon_gen, progress.clone())
            });
            self.finish_if_generation(mon_gen, final_snap, ok);
        }
    }

    fn reserve_start(&self, start_snap: UpdateSnapshot) -> Option<u64> {
        let (mon_gen, listener) = {
            let mut guard = util::lock(&self.state);
            if guard.monitoring {
                return None;
            }
            guard.monitoring = true;
            guard.generation = guard.generation.wrapping_add(1);
            guard.snapshot = start_snap.clone();
            (guard.generation, guard.listener.clone())
        };
        self.notify(listener, &start_snap, None);
        Some(mon_gen)
    }

    pub fn start_with<FRun>(&self, start_snap: UpdateSnapshot, run_fn: FRun) -> bool
    where
        FRun: FnOnce(&dyn Fn(&UpdateSnapshot)) -> (UpdateSnapshot, bool),
    {
        let Some(mon_gen) = self.reserve_start(start_snap) else {
            return false;
        };
        let (final_snap, ok) =
            run_fn(&|progress| self.publish_if_generation(mon_gen, progress.clone()));
        self.finish_if_generation(mon_gen, final_snap, ok);
        true
    }
}

static MANAGER: OnceLock<UpdateManager> = OnceLock::new();

pub fn manager() -> &'static UpdateManager {
    MANAGER.get_or_init(UpdateManager::new)
}

pub fn set_listener(listener: UpdateListener) {
    manager().set_listener(Some(listener));
}

pub fn parse_channel(raw: &str) -> Result<UpdateChannel, String> {
    match raw {
        "release" => Ok(UpdateChannel::Release),
        "main" => Ok(UpdateChannel::Main),
        _ => Err(format!(
            "Invalid update channel '{raw}'. Expected 'release' or 'main'."
        )),
    }
}

pub fn parse_proc_stat(raw: &str) -> Option<(char, u64)> {
    let rparen = raw.rfind(')')?;
    let rest = raw.get(rparen + 2..)?;
    let mut fields = rest.split_ascii_whitespace();
    let state = fields.next()?.chars().next()?;
    // Field 3 (state) is consumed as index 0; field 22 (starttime) is index 19,
    // which is the 19th item remaining (nth(18)).
    let start_ticks = fields.nth(18)?.parse::<u64>().ok()?;
    Some((state, start_ticks))
}

pub fn is_proc_alive_with(
    pid: Option<u32>,
    expected_ticks: Option<u64>,
    reader: &dyn Fn(u32) -> Option<String>,
) -> bool {
    let (Some(pid), Some(expected)) = (pid, expected_ticks) else {
        return false;
    };
    if pid == 0 {
        return false;
    }
    let Some(raw) = reader(pid) else {
        return false;
    };
    match parse_proc_stat(&raw) {
        Some((state, ticks)) => state != 'Z' && ticks == expected,
        None => false,
    }
}

fn read_proc_stat_fs(pid: u32) -> Option<String> {
    std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()
}

fn run_git_cmd_with(git_bin: &Path, cwd: &Path, args: &[&str]) -> Result<String, String> {
    let out = Command::new(git_bin)
        .args(args)
        .current_dir(cwd)
        .env("GIT_TERMINAL_PROMPT", "0")
        .output()
        .map_err(|e| format!("Failed to run git: {e}"))?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(if stderr.is_empty() {
            format!("git {} failed", args.join(" "))
        } else {
            stderr
        });
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn build_augmented_tool_path(identity: &SourceIdentity, base_path: Option<&OsStr>) -> OsString {
    let mut dirs: Vec<PathBuf> = Vec::new();
    for bin in [&identity.python_bin, &identity.git_bin, &identity.cargo_bin] {
        if let Some(parent) = bin.parent() {
            if !parent.as_os_str().is_empty() && !dirs.iter().any(|d| d == parent) {
                dirs.push(parent.to_path_buf());
            }
        }
    }
    if let Some(raw) = base_path {
        for dir in std::env::split_paths(raw) {
            if !dirs.iter().any(|d| d == &dir) {
                dirs.push(dir);
            }
        }
    }
    std::env::join_paths(dirs).unwrap_or_else(|_| base_path.unwrap_or_default().to_os_string())
}

fn unsupported_install_reason(
    current_exe: Option<&Path>,
    flatpak_id: Option<&str>,
    appimage: Option<&str>,
) -> String {
    let exe_str = current_exe
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_default();
    if flatpak_id.is_some_and(|v| !v.trim().is_empty()) || exe_str.starts_with("/app/") {
        return "Source updates are unavailable in Flatpak builds. Update through Flatpak or run a source-managed build via scripts/dev-loaf.".to_string();
    }
    if appimage.is_some_and(|v| !v.trim().is_empty()) || exe_str.contains(".mount_") {
        return "Source updates are unavailable in AppImage builds. Update by replacing the AppImage or run a source-managed build via scripts/dev-loaf.".to_string();
    }
    if exe_str.starts_with("/nix/store/") {
        return "Source updates are unavailable in Nix package builds. Update through Nix or run a source-managed build via scripts/dev-loaf.".to_string();
    }
    if exe_str.starts_with("/usr/") || exe_str.starts_with("/opt/") || exe_str.starts_with("/snap/")
    {
        return "Source updates are unavailable for packaged or system installations. Update through your package manager or run a source-managed build via scripts/dev-loaf.".to_string();
    }
    "Source updates are only available when running a source-managed build launched via scripts/dev-loaf.".to_string()
}

pub type GitRunner<'a> = dyn Fn(&Path, &Path, &[&str]) -> Result<String, String> + 'a;

pub fn detect_source_context_with(
    env_source_root: Option<&str>,
    current_exe: Option<&Path>,
    flatpak_id: Option<&str>,
    appimage: Option<&str>,
    find_tool: &dyn Fn(&str) -> Option<PathBuf>,
    git_runner: &GitRunner<'_>,
) -> Result<SourceIdentity, String> {
    let raw_root = match env_source_root.map(str::trim).filter(|s| !s.is_empty()) {
        Some(v) => v,
        None => {
            return Err(unsupported_install_reason(
                current_exe,
                flatpak_id,
                appimage,
            ))
        }
    };

    if flatpak_id.is_some_and(|v| !v.trim().is_empty())
        || appimage.is_some_and(|v| !v.trim().is_empty())
    {
        return Err(unsupported_install_reason(
            current_exe,
            flatpak_id,
            appimage,
        ));
    }

    let source_root = std::fs::canonicalize(raw_root).map_err(|e| {
        format!(
            "Source updates unavailable: LOAF_SOURCE_ROOT '{raw_root}' is not accessible ({e})."
        )
    })?;
    if !source_root.is_dir() {
        return Err(format!(
            "Source updates unavailable: '{}' is not a directory.",
            source_root.display()
        ));
    }

    let dev_loaf = source_root.join("scripts/dev-loaf");
    let update_helper = source_root.join("scripts/update-loaf");
    if !dev_loaf.is_file() || !update_helper.is_file() {
        return Err(format!(
            "Source updates unavailable: '{}' does not contain scripts/dev-loaf and scripts/update-loaf.",
            source_root.display()
        ));
    }

    let python_bin = find_tool("python3").ok_or_else(|| {
        "Source updates unavailable: 'python3' was not found in PATH (no automatic installation is performed).".to_string()
    })?;
    let git_bin = find_tool("git").ok_or_else(|| {
        "Source updates unavailable: 'git' was not found in PATH (no automatic installation is performed).".to_string()
    })?;
    let cargo_bin = find_tool("cargo").ok_or_else(|| {
        "Source updates unavailable: 'cargo' was not found in PATH (no automatic toolchain installation is performed).".to_string()
    })?;

    let exe = current_exe.ok_or_else(|| {
        "Source updates unavailable: could not determine the running executable path.".to_string()
    })?;
    let exe_str = exe.to_string_lossy();
    if exe_str.starts_with("/nix/store/")
        || exe_str.starts_with("/app/")
        || exe_str.starts_with("/usr/")
        || exe_str.starts_with("/opt/")
        || exe_str.starts_with("/snap/")
    {
        return Err(unsupported_install_reason(
            current_exe,
            flatpak_id,
            appimage,
        ));
    }

    let launcher_dir = source_root.join("target/dev-launcher");
    let expected_exe_raw = launcher_dir.join("loaf");
    let canonical_exe = std::fs::canonicalize(exe).map_err(|_| {
        format!(
            "Source updates unavailable: current executable '{}' could not be resolved; launch via scripts/dev-loaf.",
            exe.display()
        )
    })?;
    let canonical_expected = std::fs::canonicalize(&expected_exe_raw).map_err(|_| {
        format!(
            "Source updates unavailable: expected cached launcher executable at '{}' was not found; launch via scripts/dev-loaf.",
            expected_exe_raw.display()
        )
    })?;
    if canonical_exe != canonical_expected {
        return Err(format!(
            "Source updates unavailable: current executable '{}' is not the cached target/dev-launcher/loaf binary for '{}'. Launch via scripts/dev-loaf.",
            exe.display(),
            source_root.display()
        ));
    }

    let inside = git_runner(
        &git_bin,
        &source_root,
        &["rev-parse", "--is-inside-work-tree"],
    )
    .map_err(|_| {
        format!(
            "Source updates unavailable: '{}' is not a valid Git working tree.",
            source_root.display()
        )
    })?;
    if inside.trim() != "true" {
        return Err(format!(
            "Source updates unavailable: '{}' is not inside a Git working tree.",
            source_root.display()
        ));
    }

    let top_raw =
        git_runner(&git_bin, &source_root, &["rev-parse", "--show-toplevel"]).map_err(|_| {
            format!(
                "Source updates unavailable: could not determine Git top-level directory for '{}'.",
                source_root.display()
            )
        })?;
    let top_canon = std::fs::canonicalize(top_raw.trim())
        .map_err(|e| format!("Source updates unavailable: Git top-level path is invalid ({e})."))?;
    if top_canon != source_root {
        return Err(format!(
            "Source updates unavailable: '{}' must be the Git worktree top-level directory (found '{}').",
            source_root.display(),
            top_canon.display()
        ));
    }

    let common_raw = git_runner(&git_bin, &source_root, &["rev-parse", "--git-common-dir"])
        .map_err(|e| {
            format!("Source updates unavailable: could not locate Git common directory ({e}).")
        })?;
    let common_candidate = Path::new(common_raw.trim());
    let common_joined = if common_candidate.is_absolute() {
        common_candidate.to_path_buf()
    } else {
        source_root.join(common_candidate)
    };
    let git_common_dir = std::fs::canonicalize(&common_joined).unwrap_or(common_joined);

    Ok(SourceIdentity {
        status_path: launcher_dir.join("update-status.json"),
        log_path: launcher_dir.join("update.log"),
        journal_path: git_common_dir.join("loaf-updater-journal.json"),
        source_root,
        launcher_dir,
        update_helper,
        python_bin,
        git_bin,
        cargo_bin,
        git_common_dir,
    })
}

fn read_bounded_file(path: &Path, max_bytes: u64) -> Result<Option<Vec<u8>>, String> {
    let file = match File::open(path) {
        Ok(f) => f,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("Could not read '{}': {e}", path.display())),
    };
    let meta = file
        .metadata()
        .map_err(|e| format!("Could not inspect '{}': {e}", path.display()))?;
    if !meta.is_file() {
        return Err(format!("'{}' is not a regular file.", path.display()));
    }
    let mut buf = Vec::new();
    file.take(max_bytes + 1)
        .read_to_end(&mut buf)
        .map_err(|e| format!("Could not read '{}': {e}", path.display()))?;
    if (buf.len() as u64) > max_bytes {
        return Err(format!(
            "Status file '{}' exceeds maximum allowed size ({} bytes).",
            path.display(),
            max_bytes
        ));
    }
    Ok(Some(buf))
}

fn req_nonempty_str(
    obj: &serde_json::Map<String, serde_json::Value>,
    key: &str,
) -> Result<String, String> {
    match obj.get(key) {
        Some(serde_json::Value::String(s)) if !s.is_empty() => Ok(s.clone()),
        Some(serde_json::Value::String(_)) => Err(format!("Status field '{key}' is empty.")),
        _ => Err(format!("Status field '{key}' must be a string.")),
    }
}

fn req_str(obj: &serde_json::Map<String, serde_json::Value>, key: &str) -> Result<String, String> {
    match obj.get(key) {
        Some(serde_json::Value::String(s)) => Ok(s.clone()),
        _ => Err(format!("Status field '{key}' must be a string.")),
    }
}

fn opt_str(
    obj: &serde_json::Map<String, serde_json::Value>,
    key: &str,
) -> Result<Option<String>, String> {
    match obj.get(key) {
        None | Some(serde_json::Value::Null) => Ok(None),
        Some(serde_json::Value::String(s)) => Ok(Some(s.clone())),
        _ => Err(format!("Status field '{key}' must be a string or null.")),
    }
}

fn opt_pos_u32(
    obj: &serde_json::Map<String, serde_json::Value>,
    key: &str,
) -> Result<Option<u32>, String> {
    match obj.get(key) {
        None | Some(serde_json::Value::Null) => Ok(None),
        Some(serde_json::Value::Number(n)) => {
            let v = n
                .as_u64()
                .ok_or_else(|| format!("Status field '{key}' must be a positive integer."))?;
            if v == 0 || v > u64::from(u32::MAX) {
                return Err(format!("Status field '{key}' is out of PID range."));
            }
            Ok(Some(v as u32))
        }
        _ => Err(format!(
            "Status field '{key}' must be a positive integer or null."
        )),
    }
}

fn opt_u64(
    obj: &serde_json::Map<String, serde_json::Value>,
    key: &str,
) -> Result<Option<u64>, String> {
    match obj.get(key) {
        None | Some(serde_json::Value::Null) => Ok(None),
        Some(serde_json::Value::Number(n)) => n
            .as_u64()
            .map(Some)
            .ok_or_else(|| format!("Status field '{key}' must be a non-negative integer.")),
        _ => Err(format!("Status field '{key}' must be an integer or null.")),
    }
}

fn parse_conflicts(
    obj: &serde_json::Map<String, serde_json::Value>,
) -> Result<Vec<String>, String> {
    match obj.get("conflicts") {
        None | Some(serde_json::Value::Null) => Ok(Vec::new()),
        Some(serde_json::Value::Array(items)) => {
            let mut out = Vec::with_capacity(items.len());
            for item in items {
                match item {
                    serde_json::Value::String(s) => out.push(s.clone()),
                    _ => {
                        return Err(
                            "Status field 'conflicts' must contain only strings.".to_string()
                        )
                    }
                }
            }
            Ok(out)
        }
        _ => Err("Status field 'conflicts' must be an array of strings.".to_string()),
    }
}

fn parse_backup_obj(
    val: Option<&serde_json::Value>,
    fallback_journal_path: Option<&Path>,
) -> Result<Option<BackupInfo>, String> {
    let Some(v) = val else {
        return Ok(None);
    };
    if v.is_null() {
        return Ok(None);
    }
    let obj = v
        .as_object()
        .ok_or_else(|| "Status field 'backup' must be an object or null.".to_string())?;
    let mut journal_path = opt_str(obj, "journal_path")?;
    if journal_path.is_none() {
        journal_path = fallback_journal_path.map(|p| p.display().to_string());
    }
    Ok(Some(BackupInfo {
        source_root: opt_str(obj, "source_root")?,
        stash_oid: opt_str(obj, "stash_oid")?,
        stash_marker: opt_str(obj, "stash_marker")?,
        journal_path,
    }))
}

pub fn parse_status_bytes(bytes: &[u8]) -> Result<StatusRecord, String> {
    let val: serde_json::Value =
        serde_json::from_slice(bytes).map_err(|e| format!("Malformed update status JSON: {e}"))?;
    let obj = val
        .as_object()
        .ok_or_else(|| "Update status JSON must be an object.".to_string())?;

    let state = req_nonempty_str(obj, "state")?;
    if !matches!(state.as_str(), "running" | "succeeded" | "failed") {
        return Err(format!("Invalid update status state '{state}'."));
    }
    let channel = req_nonempty_str(obj, "channel")?;
    parse_channel(&channel)?;
    let stage = req_nonempty_str(obj, "stage")?;
    let message = req_str(obj, "message")?;
    let conflicts = parse_conflicts(obj)?;
    let backup = parse_backup_obj(obj.get("backup"), None)?;
    let operation_id = req_nonempty_str(obj, "operation_id")?;
    let pid = opt_pos_u32(obj, "pid")?;
    let pid_start_ticks = opt_u64(obj, "pid_start_ticks")?;
    let target_commit = opt_str(obj, "target_commit")?;

    Ok(StatusRecord {
        state,
        channel,
        stage,
        message,
        conflicts,
        backup,
        operation_id,
        pid,
        pid_start_ticks,
        target_commit,
    })
}

pub fn parse_status_file(path: &Path) -> Result<Option<StatusRecord>, String> {
    let Some(bytes) = read_bounded_file(path, MAX_STATUS_BYTES)? else {
        return Ok(None);
    };
    parse_status_bytes(&bytes).map(Some)
}

fn read_recovery_journal(journal_path: &Path) -> Option<Result<BackupInfo, String>> {
    match read_bounded_file(journal_path, MAX_STATUS_BYTES) {
        Ok(None) => None,
        Ok(Some(bytes)) => match serde_json::from_slice::<serde_json::Value>(&bytes) {
            Ok(val) => match parse_backup_obj(Some(&val), Some(journal_path)) {
                Ok(Some(info)) => Some(Ok(info)),
                Ok(None) => Some(Err("Recovery journal is empty.".to_string())),
                Err(e) => Some(Err(e)),
            },
            Err(e) => Some(Err(format!("Malformed recovery journal: {e}"))),
        },
        Err(e) => Some(Err(e)),
    }
}

struct SnapshotParams<'a> {
    supported: bool,
    busy: bool,
    source_root: Option<&'a Path>,
    state: &'a str,
    channel: &'a str,
    stage: &'a str,
    message: String,
    conflicts: Vec<String>,
    backup: Option<BackupInfo>,
    operation_id: &'a str,
    target_commit: Option<String>,
    log_path: Option<&'a Path>,
}

fn build_snapshot(p: SnapshotParams<'_>) -> UpdateSnapshot {
    let details = serde_json::json!({
        "checked": true,
        "supported": p.supported,
        "source_root": p.source_root.map(|root| root.display().to_string()).unwrap_or_default(),
        "state": p.state,
        "channel": p.channel,
        "stage": p.stage,
        "message": p.message,
        "conflicts": p.conflicts,
        "backup": p.backup,
        "operation_id": p.operation_id,
        "target_commit": p.target_commit,
        "log_path": p.log_path.map(|path| path.display().to_string()),
    });
    UpdateSnapshot {
        supported: p.supported,
        busy: p.busy,
        status: p.message,
        details_json: details.to_string(),
    }
}

fn snapshot_from_record(
    identity: &SourceIdentity,
    rec: &StatusRecord,
    busy: bool,
) -> UpdateSnapshot {
    let message = if rec.state == "succeeded" && rec.message.trim().is_empty() {
        "Update completed; new build is ready for the next launch.".to_string()
    } else {
        rec.message.clone()
    };
    build_snapshot(SnapshotParams {
        supported: true,
        busy,
        source_root: Some(&identity.source_root),
        state: &rec.state,
        channel: &rec.channel,
        stage: &rec.stage,
        message,
        conflicts: rec.conflicts.clone(),
        backup: rec.backup.clone(),
        operation_id: &rec.operation_id,
        target_commit: rec.target_commit.clone(),
        log_path: Some(&identity.log_path),
    })
}

fn interrupted_snapshot(
    identity: &SourceIdentity,
    channel: &str,
    operation_id: &str,
    base_message: String,
    existing_backup: Option<BackupInfo>,
    target_commit: Option<String>,
) -> UpdateSnapshot {
    let journal = read_recovery_journal(&identity.journal_path);
    let (stage, msg, backup) = match journal {
        Some(Ok(j_backup)) => {
            let stash_desc = j_backup
                .stash_oid
                .as_deref()
                .map(|oid| format!("backup stash {oid}"))
                .or_else(|| {
                    j_backup
                        .stash_marker
                        .as_deref()
                        .map(|m| format!("stash marker '{m}'"))
                })
                .unwrap_or_else(|| "preserved backup".to_string());
            let jpath = j_backup
                .journal_path
                .clone()
                .unwrap_or_else(|| identity.journal_path.display().to_string());
            (
                "recovery_required",
                format!(
                    "{base_message} Recovery required before retrying: {stash_desc}; journal at '{jpath}'. Inspect git status before removing the journal."
                ),
                Some(j_backup),
            )
        }
        Some(Err(j_err)) => (
            "recovery_required",
            format!(
                "{base_message} Recovery journal at '{}' could not be parsed ({j_err}).",
                identity.journal_path.display()
            ),
            existing_backup,
        ),
        None => ("interrupted", base_message, existing_backup),
    };
    build_snapshot(SnapshotParams {
        supported: true,
        busy: false,
        source_root: Some(&identity.source_root),
        state: "failed",
        channel,
        stage,
        message: msg,
        conflicts: Vec::new(),
        backup,
        operation_id,
        target_commit,
        log_path: Some(&identity.log_path),
    })
}

fn finalize_completed_record(
    identity: &SourceIdentity,
    rec: &StatusRecord,
) -> (UpdateSnapshot, bool) {
    if rec.state == "succeeded" {
        if identity.journal_path.exists() {
            let snap = interrupted_snapshot(
                identity,
                &rec.channel,
                &rec.operation_id,
                "Recovery journal is still present from an incomplete integration.".to_string(),
                rec.backup.clone(),
                rec.target_commit.clone(),
            );
            return (snap, false);
        }
        return (snapshot_from_record(identity, rec, false), true);
    }
    let mut rec_with_journal = rec.clone();
    if rec_with_journal.backup.is_none() {
        if let Some(Ok(j_backup)) = read_recovery_journal(&identity.journal_path) {
            rec_with_journal.backup = Some(j_backup);
        }
    }
    (
        snapshot_from_record(identity, &rec_with_journal, false),
        false,
    )
}

pub fn inspect_disk_state_with(
    identity: &SourceIdentity,
    proc_reader: &dyn Fn(u32) -> Option<String>,
) -> (UpdateSnapshot, Option<StatusRecord>) {
    match parse_status_file(&identity.status_path) {
        Err(parse_err) => {
            let snap = interrupted_snapshot(
                identity,
                "",
                "",
                format!("Could not read previous update status ({parse_err})."),
                None,
                None,
            );
            (snap, None)
        }
        Ok(None) => {
            if let Some(journal) = read_recovery_journal(&identity.journal_path) {
                let (msg, backup) = match journal {
                    Ok(info) => {
                        let oid = info.stash_oid.as_deref().unwrap_or("unknown");
                        (
                            format!(
                                "Previous update integration requires manual recovery (backup stash {oid}, journal '{}').",
                                identity.journal_path.display()
                            ),
                            Some(info),
                        )
                    }
                    Err(e) => (
                        format!(
                            "Unreadable recovery journal at '{}': {e}.",
                            identity.journal_path.display()
                        ),
                        None,
                    ),
                };
                let snap = build_snapshot(SnapshotParams {
                    supported: true,
                    busy: false,
                    source_root: Some(&identity.source_root),
                    state: "failed",
                    channel: "",
                    stage: "recovery_required",
                    message: msg,
                    conflicts: Vec::new(),
                    backup,
                    operation_id: "",
                    target_commit: None,
                    log_path: Some(&identity.log_path),
                });
                return (snap, None);
            }
            let snap = build_snapshot(SnapshotParams {
                supported: true,
                busy: false,
                source_root: Some(&identity.source_root),
                state: "idle",
                channel: "",
                stage: "",
                message: String::new(),
                conflicts: Vec::new(),
                backup: None,
                operation_id: "",
                target_commit: None,
                log_path: Some(&identity.log_path),
            });
            (snap, None)
        }
        Ok(Some(rec)) => match rec.state.as_str() {
            "running" => {
                if is_proc_alive_with(rec.pid, rec.pid_start_ticks, proc_reader) {
                    let snap = snapshot_from_record(identity, &rec, true);
                    return (snap, Some(rec));
                }
                let snap = interrupted_snapshot(
                    identity,
                    &rec.channel,
                    &rec.operation_id,
                    "Previous update helper stopped before completing; original build remains active."
                        .to_string(),
                    rec.backup.clone(),
                    rec.target_commit.clone(),
                );
                (snap, None)
            }
            "succeeded" | "failed" => (finalize_completed_record(identity, &rec).0, None),
            _ => (finalize_completed_record(identity, &rec).0, None),
        },
    }
}

fn read_bounded_log_tail(log_path: &Path, pre_launch_len: u64) -> Option<String> {
    let mut file = File::open(log_path).ok()?;
    let len = file.metadata().ok()?.len();
    let start = if len >= pre_launch_len {
        pre_launch_len.max(len.saturating_sub(MAX_LOG_TAIL_BYTES))
    } else {
        len.saturating_sub(MAX_LOG_TAIL_BYTES)
    };
    file.seek(SeekFrom::Start(start)).ok()?;
    let mut buf = Vec::new();
    file.take(MAX_LOG_TAIL_BYTES).read_to_end(&mut buf).ok()?;
    let text = String::from_utf8_lossy(&buf);
    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if lines.is_empty() {
        return None;
    }
    let tail = lines[lines.len().saturating_sub(3)..].join(" | ");
    let clipped: String = tail.chars().take(400).collect();
    Some(clipped)
}

#[derive(serde::Deserialize)]
struct DetachOutput {
    detached_pid: u32,
    log_path: String,
}

fn spawn_detached_helper(
    identity: &SourceIdentity,
    channel: UpdateChannel,
) -> Result<DetachOutput, String> {
    let helper_path = build_augmented_tool_path(identity, std::env::var_os("PATH").as_deref());
    let mut child = Command::new(&identity.python_bin)
        .arg(&identity.update_helper)
        .arg("--channel")
        .arg(channel.as_str())
        .arg("--source-root")
        .arg(&identity.source_root)
        .arg("--detach")
        .env("PATH", helper_path)
        .current_dir(&identity.source_root)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Failed to start update helper: {e}"))?;

    let deadline = Instant::now() + DETACH_TIMEOUT;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(20)),
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("Timed out waiting for update helper launcher (--detach).".to_string());
            }
            Err(e) => return Err(format!("Failed waiting for update helper launcher: {e}")),
        }
    }

    let output = child
        .wait_with_output()
        .map_err(|e| format!("Failed reading update helper launcher output: {e}"))?;
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    if !output.status.success() {
        let detail = if !stderr.is_empty() {
            stderr
        } else if !stdout.is_empty() {
            stdout
        } else {
            format!("exit status {}", output.status)
        };
        return Err(format!("Failed to launch update helper: {detail}"));
    }

    let parsed: DetachOutput = serde_json::from_str(&stdout)
        .map_err(|e| format!("Update helper --detach returned invalid JSON ({e}): '{stdout}'"))?;
    if parsed.detached_pid == 0 || parsed.log_path.trim().is_empty() {
        return Err("Update helper --detach returned invalid PID or log path.".to_string());
    }
    Ok(parsed)
}

fn matches_launched_operation(
    rec: &StatusRecord,
    detached_pid: u32,
    expected_ticks: Option<u64>,
    prev_op_id: Option<&str>,
) -> bool {
    if rec.pid != Some(detached_pid) {
        return false;
    }
    if let Some(ticks) = expected_ticks {
        if rec.pid_start_ticks != Some(ticks) {
            return false;
        }
    }
    if let Some(prev) = prev_op_id {
        if rec.operation_id == prev {
            return false;
        }
    }
    true
}

fn dead_worker_snapshot(
    identity: &SourceIdentity,
    channel: UpdateChannel,
    log_path: &Path,
    pre_log_len: u64,
    extra_err: Option<String>,
) -> UpdateSnapshot {
    let tail = read_bounded_log_tail(log_path, pre_log_len);
    let base = match (extra_err, tail) {
        (Some(e), Some(t)) => format!("{e} ({t})"),
        (None, Some(t)) => format!("Update helper exited before reporting completion: {t}"),
        (Some(e), None) => e,
        (None, None) => "Update helper exited unexpectedly before reporting status.".to_string(),
    };
    interrupted_snapshot(identity, channel.as_str(), "", base, None, None)
}

struct MonitorTarget<'a> {
    identity: &'a SourceIdentity,
    channel: UpdateChannel,
    detached_pid: u32,
    expected_ticks: Option<u64>,
    prev_op_id: Option<&'a str>,
    log_path: &'a Path,
    pre_log_len: u64,
}

fn monitor_running_worker_with<F>(
    target: MonitorTarget<'_>,
    proc_reader: &dyn Fn(u32) -> Option<String>,
    mut on_update: F,
) -> (UpdateSnapshot, bool)
where
    F: FnMut(&UpdateSnapshot),
{
    let identity = target.identity;
    let channel = target.channel;
    let detached_pid = target.detached_pid;
    let expected_ticks = target.expected_ticks;
    let prev_op_id = target.prev_op_id;
    let log_path = target.log_path;
    let pre_log_len = target.pre_log_len;
    let mut last_snapshot: Option<UpdateSnapshot> = None;

    loop {
        match parse_status_file(&identity.status_path) {
            Ok(Some(rec))
                if matches_launched_operation(&rec, detached_pid, expected_ticks, prev_op_id) =>
            {
                match rec.state.as_str() {
                    "succeeded" | "failed" => {
                        let (snap, ok) = finalize_completed_record(identity, &rec);
                        on_update(&snap);
                        return (snap, ok);
                    }
                    _ => {
                        let snap = snapshot_from_record(identity, &rec, true);
                        if last_snapshot.as_ref() != Some(&snap) {
                            on_update(&snap);
                            last_snapshot = Some(snap);
                        }
                    }
                }
            }
            Ok(_) => {}
            Err(parse_err) => {
                if !is_proc_alive_with(Some(detached_pid), expected_ticks, proc_reader) {
                    let snap = dead_worker_snapshot(
                        identity,
                        channel,
                        log_path,
                        pre_log_len,
                        Some(format!("Update status was invalid ({parse_err}).")),
                    );
                    on_update(&snap);
                    return (snap, false);
                }
            }
        }

        if !is_proc_alive_with(Some(detached_pid), expected_ticks, proc_reader) {
            // Re-read once after observing exit to catch an atomic status write just before exit.
            if let Ok(Some(rec)) = parse_status_file(&identity.status_path) {
                if matches_launched_operation(&rec, detached_pid, expected_ticks, prev_op_id)
                    && matches!(rec.state.as_str(), "succeeded" | "failed")
                {
                    let (snap, ok) = finalize_completed_record(identity, &rec);
                    on_update(&snap);
                    return (snap, ok);
                }
            }
            let snap = dead_worker_snapshot(identity, channel, log_path, pre_log_len, None);
            on_update(&snap);
            return (snap, false);
        }

        std::thread::sleep(POLL_INTERVAL);
    }
}

pub fn launch_and_monitor_with<F>(
    identity: &SourceIdentity,
    channel: UpdateChannel,
    proc_reader: &dyn Fn(u32) -> Option<String>,
    mut on_update: F,
) -> (UpdateSnapshot, bool)
where
    F: FnMut(&UpdateSnapshot),
{
    let prev_op_id = parse_status_file(&identity.status_path)
        .ok()
        .flatten()
        .map(|r| r.operation_id);
    let pre_log_len = std::fs::metadata(&identity.log_path)
        .map(|m| m.len())
        .unwrap_or(0);

    let detach = match spawn_detached_helper(identity, channel) {
        Ok(d) => d,
        Err(err) => {
            let snap = dead_worker_snapshot(
                identity,
                channel,
                &identity.log_path,
                pre_log_len,
                Some(err),
            );
            on_update(&snap);
            return (snap, false);
        }
    };

    let log_path = PathBuf::from(&detach.log_path);
    let initial_proc = proc_reader(detach.detached_pid).and_then(|s| parse_proc_stat(&s));
    match initial_proc {
        Some((state, ticks)) if state != 'Z' => monitor_running_worker_with(
            MonitorTarget {
                identity,
                channel,
                detached_pid: detach.detached_pid,
                expected_ticks: Some(ticks),
                prev_op_id: prev_op_id.as_deref(),
                log_path: &log_path,
                pre_log_len,
            },
            proc_reader,
            on_update,
        ),
        other => {
            let expected_ticks = other.map(|(_, t)| t);
            if let Ok(Some(rec)) = parse_status_file(&identity.status_path) {
                if matches_launched_operation(
                    &rec,
                    detach.detached_pid,
                    expected_ticks,
                    prev_op_id.as_deref(),
                ) && matches!(rec.state.as_str(), "succeeded" | "failed")
                {
                    let (snap, ok) = finalize_completed_record(identity, &rec);
                    on_update(&snap);
                    return (snap, ok);
                }
            }
            let snap = dead_worker_snapshot(identity, channel, &log_path, pre_log_len, None);
            on_update(&snap);
            (snap, false)
        }
    }
}

fn resolve_runtime_identity() -> &'static Result<SourceIdentity, String> {
    manager().identity.get_or_init(|| {
        let env_root = std::env::var("LOAF_SOURCE_ROOT").ok();
        let exe = std::env::current_exe().ok();
        let flatpak = std::env::var("FLATPAK_ID").ok();
        let appimage = std::env::var("APPIMAGE").ok();
        detect_source_context_with(
            env_root.as_deref(),
            exe.as_deref(),
            flatpak.as_deref(),
            appimage.as_deref(),
            &util::which,
            &run_git_cmd_with,
        )
    })
}

fn unsupported_snapshot(reason: &str) -> UpdateSnapshot {
    build_snapshot(SnapshotParams {
        supported: false,
        busy: false,
        source_root: None,
        state: "unsupported",
        channel: "",
        stage: "unsupported",
        message: reason.to_string(),
        conflicts: Vec::new(),
        backup: None,
        operation_id: "",
        target_commit: None,
        log_path: None,
    })
}

pub fn refresh_source_update() {
    std::thread::Builder::new()
        .name("loaf-update-refresh".into())
        .spawn(|| {
            let mgr = manager();
            let identity = match resolve_runtime_identity() {
                Ok(id) => id,
                Err(reason) => {
                    let (snap, listener) = {
                        let mut guard = util::lock(&mgr.state);
                        if guard.monitoring {
                            (guard.snapshot.clone(), guard.listener.clone())
                        } else {
                            let s = unsupported_snapshot(reason);
                            guard.generation = guard.generation.wrapping_add(1);
                            guard.snapshot = s.clone();
                            (s, guard.listener.clone())
                        }
                    };
                    mgr.notify(listener, &snap, None);
                    return;
                }
            };

            mgr.refresh_with(
                || inspect_disk_state_with(identity, &read_proc_stat_fs),
                |pid, ticks, progress| {
                    let channel = parse_status_file(&identity.status_path)
                        .ok()
                        .flatten()
                        .and_then(|r| parse_channel(&r.channel).ok())
                        .unwrap_or(UpdateChannel::Release);
                    monitor_running_worker_with(
                        MonitorTarget {
                            identity,
                            channel,
                            detached_pid: pid,
                            expected_ticks: Some(ticks),
                            prev_op_id: None,
                            log_path: &identity.log_path,
                            pre_log_len: 0,
                        },
                        &read_proc_stat_fs,
                        progress,
                    )
                },
            );
        })
        .ok();
}

pub fn start_source_update(raw_channel: &str) {
    let mgr = manager();
    let channel = match parse_channel(raw_channel) {
        Ok(c) => c,
        Err(err) => {
            let (snap, listener) = {
                let mut guard = util::lock(&mgr.state);
                if guard.monitoring {
                    return;
                }
                let s = build_snapshot(SnapshotParams {
                    supported: guard.snapshot.supported,
                    busy: false,
                    source_root: None,
                    state: "failed",
                    channel: "",
                    stage: "invalid_channel",
                    message: err.clone(),
                    conflicts: Vec::new(),
                    backup: None,
                    operation_id: "",
                    target_commit: None,
                    log_path: None,
                });
                guard.generation = guard.generation.wrapping_add(1);
                guard.snapshot = s.clone();
                (s, guard.listener.clone())
            };
            mgr.notify(listener, &snap, Some((false, err)));
            return;
        }
    };

    if let Some(Err(reason)) = mgr.identity.get() {
        let (snap, listener) = {
            let mut guard = util::lock(&mgr.state);
            if guard.monitoring {
                return;
            }
            let s = unsupported_snapshot(reason);
            guard.generation = guard.generation.wrapping_add(1);
            guard.snapshot = s.clone();
            (s, guard.listener.clone())
        };
        mgr.notify(listener, &snap, Some((false, reason.clone())));
        return;
    }

    let cached_id = mgr.identity.get().and_then(|r| r.as_ref().ok());
    let start_snap = build_snapshot(SnapshotParams {
        supported: true,
        busy: true,
        source_root: cached_id.map(|id| id.source_root.as_path()),
        state: "running",
        channel: channel.as_str(),
        stage: "starting",
        message: format!("Starting {} update...", channel.as_str()),
        conflicts: Vec::new(),
        backup: None,
        operation_id: "",
        target_commit: None,
        log_path: cached_id.map(|id| id.log_path.as_path()),
    });

    // Reserve monitoring synchronously so overlapping starts or refreshes cannot race.
    let Some(mon_gen) = mgr.reserve_start(start_snap) else {
        return;
    };

    if std::thread::Builder::new()
        .name("loaf-update-worker".into())
        .spawn(move || {
            let identity = match resolve_runtime_identity() {
                Ok(id) => id,
                Err(reason) => {
                    mgr.finish_if_generation(mon_gen, unsupported_snapshot(reason), false);
                    return;
                }
            };

            let (final_snap, ok) =
                launch_and_monitor_with(identity, channel, &read_proc_stat_fs, |progress| {
                    mgr.publish_if_generation(mon_gen, progress.clone());
                });
            mgr.finish_if_generation(mon_gen, final_snap, ok);
        })
        .is_err()
    {
        let fail_snap = build_snapshot(SnapshotParams {
            supported: cached_id.is_some(),
            busy: false,
            source_root: cached_id.map(|id| id.source_root.as_path()),
            state: "failed",
            channel: channel.as_str(),
            stage: "error",
            message: "Failed to spawn update worker thread.".to_string(),
            conflicts: Vec::new(),
            backup: None,
            operation_id: "",
            target_commit: None,
            log_path: cached_id.map(|id| id.log_path.as_path()),
        });
        mgr.finish_if_generation(mon_gen, fail_snap, false);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::sync::atomic::{AtomicU64, Ordering};

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(label: &str) -> Self {
            static SEQ: AtomicU64 = AtomicU64::new(0);
            let n = SEQ.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "loaf-update-test-{}-{}-{}",
                std::process::id(),
                n,
                label
            ));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn init_git_checkout(root: &Path) -> PathBuf {
        let out = Command::new("git")
            .args(["init", "-b", "main"])
            .current_dir(root)
            .output()
            .unwrap();
        assert!(out.status.success(), "{out:?}");
        Command::new("git")
            .args(["config", "user.name", "Loaf Test"])
            .current_dir(root)
            .output()
            .unwrap();
        Command::new("git")
            .args(["config", "user.email", "test@example.com"])
            .current_dir(root)
            .output()
            .unwrap();
        std::fs::write(root.join("README.md"), b"test\n").unwrap();
        Command::new("git")
            .args(["add", "README.md"])
            .current_dir(root)
            .output()
            .unwrap();
        Command::new("git")
            .args(["commit", "-m", "init"])
            .current_dir(root)
            .output()
            .unwrap();
        std::fs::create_dir_all(root.join("scripts")).unwrap();
        std::fs::write(root.join("scripts/dev-loaf"), b"#!/usr/bin/env python3\n").unwrap();
        std::fs::write(
            root.join("scripts/update-loaf"),
            b"#!/usr/bin/env python3\n",
        )
        .unwrap();
        let launcher_dir = root.join("target/dev-launcher");
        std::fs::create_dir_all(&launcher_dir).unwrap();
        let exe = launcher_dir.join("loaf");
        std::fs::write(&exe, b"#!/bin/sh\n").unwrap();
        exe
    }

    fn real_git(git_bin: &Path, cwd: &Path, args: &[&str]) -> Result<String, String> {
        run_git_cmd_with(git_bin, cwd, args)
    }

    fn real_or_stub_tools(name: &str) -> Option<PathBuf> {
        util::which(name).or_else(|| Some(PathBuf::from(format!("/usr/bin/{name}"))))
    }

    #[test]
    fn rejects_invalid_channels() {
        assert_eq!(parse_channel("release").unwrap(), UpdateChannel::Release);
        assert_eq!(parse_channel("main").unwrap(), UpdateChannel::Main);
        for bad in ["", "nightly", "MAIN", "release ", "release;id", "../main"] {
            assert!(parse_channel(bad).is_err(), "expected err for {bad:?}");
        }
    }

    #[test]
    fn rejects_missing_and_packaged_source_roots() {
        let err_missing = detect_source_context_with(
            None,
            Some(Path::new("/usr/bin/loaf")),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err_missing.contains("package") || err_missing.contains("dev-loaf"));

        let err_nix = detect_source_context_with(
            Some(""),
            Some(Path::new("/nix/store/abc123-loaf/bin/loaf")),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err_nix.contains("Nix") || err_nix.contains("package"));

        let err_flatpak = detect_source_context_with(
            None,
            Some(Path::new("/app/bin/loaf")),
            Some("dev.muvex.Loaf"),
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err_flatpak.contains("Flatpak"));

        let err_appimage = detect_source_context_with(
            None,
            Some(Path::new("/tmp/.mount_Loaf/usr/bin/loaf")),
            None,
            Some("/home/user/Loaf.AppImage"),
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err_appimage.contains("AppImage"));
    }

    #[test]
    fn rejects_non_source_roots_and_subdirectories() {
        let tmp = TempDir::new("non-git");
        let missing = tmp.0.join("missing");
        assert!(detect_source_context_with(
            Some(missing.to_str().unwrap()),
            Some(Path::new("/tmp/loaf")),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .is_err());

        let plain = tmp.0.join("plain");
        std::fs::create_dir_all(plain.join("scripts")).unwrap();
        std::fs::write(plain.join("scripts/dev-loaf"), b"").unwrap();
        std::fs::write(plain.join("scripts/update-loaf"), b"").unwrap();
        std::fs::create_dir_all(plain.join("target/dev-launcher")).unwrap();
        let plain_exe = plain.join("target/dev-launcher/loaf");
        std::fs::write(&plain_exe, b"").unwrap();
        let err = detect_source_context_with(
            Some(plain.to_str().unwrap()),
            Some(&plain_exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err.contains("Git"), "got: {err}");

        let repo = tmp.0.join("repo");
        std::fs::create_dir_all(&repo).unwrap();
        let _ = init_git_checkout(&repo);
        let sub = repo.join("sub");
        std::fs::create_dir_all(sub.join("scripts")).unwrap();
        std::fs::write(sub.join("scripts/dev-loaf"), b"").unwrap();
        std::fs::write(sub.join("scripts/update-loaf"), b"").unwrap();
        std::fs::create_dir_all(sub.join("target/dev-launcher")).unwrap();
        let sub_exe = sub.join("target/dev-launcher/loaf");
        std::fs::write(&sub_exe, b"").unwrap();
        let err_sub = detect_source_context_with(
            Some(sub.to_str().unwrap()),
            Some(&sub_exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(
            err_sub.contains("top-level") || err_sub.contains("Git"),
            "got: {err_sub}"
        );
    }

    #[test]
    fn rejects_mismatched_cached_executable_and_missing_tools() {
        let tmp = TempDir::new("mismatch");
        let exe = init_git_checkout(&tmp.0);
        let other_exe = tmp.0.join("target/debug/loaf");
        std::fs::create_dir_all(other_exe.parent().unwrap()).unwrap();
        std::fs::write(&other_exe, b"").unwrap();

        let err_exe = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&other_exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        assert!(err_exe.contains("dev-launcher/loaf"), "got: {err_exe}");

        let missing_cargo = |name: &str| {
            if name == "cargo" {
                None
            } else {
                real_or_stub_tools(name)
            }
        };
        let err_tool = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &missing_cargo,
            &real_git,
        )
        .unwrap_err();
        assert!(err_tool.contains("cargo"), "got: {err_tool}");

        let ok = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap();
        assert_eq!(ok.source_root, std::fs::canonicalize(&tmp.0).unwrap());
    }

    #[test]
    fn rejects_malformed_oversized_and_bad_field_types_status() {
        let tmp = TempDir::new("bad-status");
        let p = tmp.0.join("update-status.json");

        std::fs::write(&p, b"{not json").unwrap();
        assert!(parse_status_file(&p).is_err());

        let big = vec![b' '; (MAX_STATUS_BYTES as usize) + 64];
        std::fs::write(&p, &big).unwrap();
        let err_big = parse_status_file(&p).unwrap_err();
        assert!(
            err_big.contains("exceeds") || err_big.contains("size"),
            "got: {err_big}"
        );

        // Unreadable (directory at status path)
        std::fs::remove_file(&p).unwrap();
        std::fs::create_dir_all(&p).unwrap();
        assert!(parse_status_file(&p).is_err());
        std::fs::remove_dir_all(&p).unwrap();

        for bad_json in [
            r#"[]"#,
            r#"{"state":123,"channel":"release","stage":"fetch","message":"x","operation_id":"a"}"#,
            r#"{"state":"bogus","channel":"release","stage":"fetch","message":"x","operation_id":"a"}"#,
            r#"{"state":"running","channel":"nightly","stage":"fetch","message":"x","operation_id":"a"}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","conflicts":"not-array"}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","conflicts":[1]}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","pid":"123"}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","pid":0}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","pid_start_ticks":true}"#,
            r#"{"state":"running","channel":"release","stage":"fetch","message":"x","operation_id":"a","backup":[]}"#,
        ] {
            std::fs::write(&p, bad_json).unwrap();
            assert!(
                parse_status_file(&p).is_err(),
                "accepted bad json: {bad_json}"
            );
        }

        // Verify chmod 000 unreadable file error when non-root.
        std::fs::write(&p, b"{}").unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o000)).unwrap();
        let perm_res = parse_status_file(&p);
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(perm_res.is_err());
    }

    #[test]
    fn handles_proc_stat_dead_pid_zombie_and_pid_reuse() {
        let stat_line = "4242 (python3 ) helper) S 1 4242 4242 0 -1 4194304 10 0 0 0 1 0 0 0 20 0 1 0 987654 1000 100";
        assert_eq!(parse_proc_stat(stat_line), Some(('S', 987654)));

        let self_stat = read_proc_stat_fs(std::process::id()).unwrap();
        assert!(parse_proc_stat(&self_stat).is_some());

        let zombie_line =
            "4242 (python3) Z 1 4242 4242 0 -1 4194304 10 0 0 0 1 0 0 0 20 0 1 0 987654 1000 100";
        assert!(!is_proc_alive_with(Some(4242), Some(987654), &|_| Some(
            zombie_line.to_string()
        )));
        assert!(!is_proc_alive_with(Some(4242), Some(111111), &|_| Some(
            stat_line.to_string()
        )));
        assert!(!is_proc_alive_with(Some(4242), Some(987654), &|_| None));
        assert!(is_proc_alive_with(Some(4242), Some(987654), &|_| Some(
            stat_line.to_string()
        )));

        let tmp = TempDir::new("reopen");
        let exe = init_git_checkout(&tmp.0);
        let id = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap();

        std::fs::write(
            &id.journal_path,
            r#"{"operation_id":"op-dead","stash_oid":"cafe9999","stash_marker":"loaf-update:op-dead","source_root":"/tmp/x"}"#,
        )
        .unwrap();
        std::fs::write(
            &id.status_path,
            r#"{"state":"running","channel":"release","stage":"restore","message":"Restoring","conflicts":[],"backup":null,"operation_id":"op-dead","pid":4242,"pid_start_ticks":987654}"#,
        )
        .unwrap();

        let (snap_dead, active) = inspect_disk_state_with(&id, &|_| Some(zombie_line.to_string()));
        assert!(!snap_dead.busy);
        assert!(active.is_none());
        let details: serde_json::Value = serde_json::from_str(&snap_dead.details_json).unwrap();
        assert_eq!(details["state"], "failed");
        assert_eq!(details["backup"]["stash_oid"], "cafe9999");

        std::fs::remove_file(&id.journal_path).unwrap();
        let (snap_live, active_live) =
            inspect_disk_state_with(&id, &|_| Some(stat_line.to_string()));
        assert!(snap_live.busy);
        assert!(active_live.is_some());
    }

    #[test]
    fn rejects_stale_success_on_fast_helper_failure_and_accepts_fast_new_success() {
        let tmp = TempDir::new("fast-helper");
        let exe = init_git_checkout(&tmp.0);
        let id = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap();

        std::fs::write(
            &id.status_path,
            r#"{"state":"succeeded","channel":"release","stage":"complete","message":"Old success; ready for the next launch.","conflicts":[],"backup":null,"operation_id":"op-old","pid":1111,"pid_start_ticks":1}"#,
        )
        .unwrap();

        std::fs::write(
            &id.update_helper,
            r#"#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[sys.argv.index("--source-root") + 1])
log = root / "target/dev-launcher/update.log"
with log.open("a") as f:
    p = subprocess.Popen([sys.executable, "-c", "print('Error: duplicate update in progress')"], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
print(json.dumps({"detached_pid": p.pid, "log_path": str(log)}), flush=True)
"#,
        )
        .unwrap();

        let (final_fail, ok_fail) =
            launch_and_monitor_with(&id, UpdateChannel::Main, &read_proc_stat_fs, |_| {});
        assert!(!ok_fail);
        assert!(!final_fail.busy);
        assert!(
            !final_fail.status.contains("Old success"),
            "got stale success: {}",
            final_fail.status
        );
        assert!(
            final_fail.status.contains("duplicate update in progress"),
            "got: {}",
            final_fail.status
        );

        std::fs::write(
            &id.update_helper,
            r#"#!/usr/bin/env python3
import json, os, subprocess, sys
from pathlib import Path
root = Path(sys.argv[sys.argv.index("--source-root") + 1])
log = root / "target/dev-launcher/update.log"
worker = """
import json, os
from pathlib import Path
raw = Path('/proc/self/stat').read_text()
ticks = int(raw[raw.rfind(')') + 2:].split()[19])
p = Path(%r)
p.write_text(json.dumps({"state":"succeeded","channel":"main","stage":"complete","message":"Updated from main; ready for the next launch.","conflicts":[],"backup":None,"operation_id":"op-fast-ok","pid":os.getpid(),"pid_start_ticks":ticks}))
""" % str(root / "target/dev-launcher/update-status.json")
with log.open("a") as f:
    p = subprocess.Popen([sys.executable, "-c", worker], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
print(json.dumps({"detached_pid": p.pid, "log_path": str(log)}), flush=True)
"#,
        )
        .unwrap();

        let (final_ok, ok_flag) =
            launch_and_monitor_with(&id, UpdateChannel::Main, &read_proc_stat_fs, |_| {});
        assert!(ok_flag, "expected success, got: {final_ok:?}");
        assert!(!final_ok.busy);
        assert!(final_ok.status.contains("ready for the next launch"));
    }

    #[test]
    fn unsupported_mode_does_not_mutate_files_and_cached_identity_survives_replacement() {
        let tmp = TempDir::new("unsup-and-replace");
        let exe = init_git_checkout(&tmp.0);
        let id = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap();

        // Unsupported context does not touch files.
        let uninit_dir = tmp.0.join("no-repo");
        std::fs::create_dir_all(&uninit_dir).unwrap();
        let err = detect_source_context_with(
            Some(uninit_dir.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap_err();
        let snap = unsupported_snapshot(&err);
        assert!(!snap.supported);
        assert!(!snap.busy);
        assert!(!uninit_dir.join("target").exists());

        // Cached SourceIdentity remains usable after atomic binary replacement.
        let tmp_bin = id.launcher_dir.join(".loaf.tmp");
        std::fs::write(&tmp_bin, b"new-binary-bytes").unwrap();
        std::fs::rename(&tmp_bin, &exe).unwrap();
        let (post_replace_snap, _) = inspect_disk_state_with(&id, &read_proc_stat_fs);
        assert!(post_replace_snap.supported);
        assert!(!post_replace_snap.busy);
    }

    #[test]
    fn completed_success_with_remaining_journal_requires_recovery() {
        let tmp = TempDir::new("u1-journal-success");
        let exe = init_git_checkout(&tmp.0);
        let id = detect_source_context_with(
            Some(tmp.0.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &real_or_stub_tools,
            &real_git,
        )
        .unwrap();

        std::fs::write(
            &id.journal_path,
            r#"{"operation_id":"op-j1","stash_oid":"beef7777","stash_marker":"loaf-update:op-j1","source_root":"/tmp/x"}"#,
        )
        .unwrap();

        // 1. Normal monitored path: helper stays alive briefly, writes succeeded while journal remains.
        std::fs::write(
            &id.update_helper,
            r#"#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[sys.argv.index("--source-root") + 1])
log = root / "target/dev-launcher/update.log"
worker = """
import json, os, time
from pathlib import Path
raw = Path('/proc/self/stat').read_text()
ticks = int(raw[raw.rfind(')') + 2:].split()[19])
p = Path(%r)
p.write_text(json.dumps({"state":"running","channel":"release","stage":"publish","message":"Publishing","conflicts":[],"backup":None,"operation_id":"op-j1","pid":os.getpid(),"pid_start_ticks":ticks}))
time.sleep(0.25)
p.write_text(json.dumps({"state":"succeeded","channel":"release","stage":"complete","message":"Updated; ready for the next launch.","conflicts":[],"backup":None,"operation_id":"op-j1","pid":os.getpid(),"pid_start_ticks":ticks}))
""" % str(root / "target/dev-launcher/update-status.json")
with log.open("a") as f:
    p = subprocess.Popen([sys.executable, "-c", worker], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
print(json.dumps({"detached_pid": p.pid, "log_path": str(log)}), flush=True)
"#,
        )
        .unwrap();

        let (norm_snap, norm_ok) =
            launch_and_monitor_with(&id, UpdateChannel::Release, &read_proc_stat_fs, |_| {});
        assert!(!norm_ok, "must not succeed while recovery journal remains");
        assert!(!norm_snap.busy);
        let norm_details: serde_json::Value =
            serde_json::from_str(&norm_snap.details_json).unwrap();
        assert_eq!(norm_details["state"], "failed");
        assert_eq!(norm_details["stage"], "recovery_required");
        assert_eq!(norm_details["backup"]["stash_oid"], "beef7777");
        assert!(id.journal_path.exists(), "backend must not delete journal");

        // 2. Fast-exit path: helper writes succeeded and exits immediately while journal remains.
        std::fs::write(
            &id.update_helper,
            r#"#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[sys.argv.index("--source-root") + 1])
log = root / "target/dev-launcher/update.log"
worker = """
import json, os
from pathlib import Path
raw = Path('/proc/self/stat').read_text()
ticks = int(raw[raw.rfind(')') + 2:].split()[19])
p = Path(%r)
p.write_text(json.dumps({"state":"succeeded","channel":"main","stage":"complete","message":"Updated; ready for the next launch.","conflicts":[],"backup":None,"operation_id":"op-j2","pid":os.getpid(),"pid_start_ticks":ticks}))
""" % str(root / "target/dev-launcher/update-status.json")
with log.open("a") as f:
    p = subprocess.Popen([sys.executable, "-c", worker], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
print(json.dumps({"detached_pid": p.pid, "log_path": str(log)}), flush=True)
"#,
        )
        .unwrap();

        let (fast_snap, fast_ok) =
            launch_and_monitor_with(&id, UpdateChannel::Main, &read_proc_stat_fs, |_| {});
        assert!(!fast_ok, "fast exit must not succeed while journal remains");
        let fast_details: serde_json::Value =
            serde_json::from_str(&fast_snap.details_json).unwrap();
        assert_eq!(fast_details["state"], "failed");
        assert_eq!(fast_details["stage"], "recovery_required");
        assert_eq!(fast_details["backup"]["stash_oid"], "beef7777");
    }

    #[test]
    fn refresh_does_not_overwrite_overlapping_start_or_active_monitor() {
        use std::sync::Barrier;

        let mgr = Arc::new(UpdateManager::new());
        let entered_io = Arc::new(Barrier::new(2));
        let release_io = Arc::new(Barrier::new(2));

        let mgr_refresh = Arc::clone(&mgr);
        let entered_c = Arc::clone(&entered_io);
        let release_c = Arc::clone(&release_io);
        let refresh_handle = std::thread::spawn(move || {
            mgr_refresh.refresh_with(
                || {
                    entered_c.wait();
                    release_c.wait();
                    (
                        UpdateSnapshot {
                            supported: true,
                            busy: false,
                            status: "stale idle".to_string(),
                            details_json: r#"{"state":"idle"}"#.to_string(),
                        },
                        None,
                    )
                },
                |_, _, _| unreachable!("stale refresh must not start monitor"),
            );
        });

        // Wait until refresh is inside disk IO, then start a real update.
        entered_io.wait();
        let started_snap = UpdateSnapshot {
            supported: true,
            busy: true,
            status: "Starting release update...".to_string(),
            details_json: r#"{"state":"running","stage":"starting"}"#.to_string(),
        };
        let mon_gen = mgr.reserve_start(started_snap.clone()).unwrap();
        release_io.wait();
        refresh_handle.join().unwrap();

        // Stale refresh must NOT overwrite the active busy state.
        let current = mgr.snapshot();
        assert!(current.busy, "stale refresh cleared busy: {current:?}");
        assert_eq!(current.status, "Starting release update...");

        // Duplicate start while monitoring must be rejected.
        assert!(mgr.reserve_start(started_snap.clone()).is_none());

        // Overlapping refresh that returns an active disk record while monitoring
        // must also be ignored without overwriting or starting a second monitor.
        let mgr_refresh2 = Arc::clone(&mgr);
        let active_rec = StatusRecord {
            state: "running".to_string(),
            channel: "main".to_string(),
            stage: "fetch".to_string(),
            message: "stale disk running".to_string(),
            conflicts: Vec::new(),
            backup: None,
            operation_id: "stale-op".to_string(),
            pid: Some(4242),
            pid_start_ticks: Some(100),
            target_commit: None,
        };
        let entered_io2 = Arc::new(Barrier::new(2));
        let release_io2 = Arc::new(Barrier::new(2));
        let entered_c2 = Arc::clone(&entered_io2);
        let release_c2 = Arc::clone(&release_io2);

        // Simulate idle-start race where refresh sees active_rec on disk, then start_with takes over.
        let mgr_race = Arc::new(UpdateManager::new());
        let mgr_race_bg = Arc::clone(&mgr_race);
        let active_clone = active_rec.clone();
        let h2 = std::thread::spawn(move || {
            mgr_race_bg.refresh_with(
                move || {
                    entered_c2.wait();
                    release_c2.wait();
                    (
                        UpdateSnapshot {
                            supported: true,
                            busy: true,
                            status: "stale disk running".to_string(),
                            details_json: r#"{"state":"running","stage":"fetch"}"#.to_string(),
                        },
                        Some(active_clone),
                    )
                },
                |_, _, _| unreachable!("stale active_rec must not attach monitor"),
            );
        });
        entered_io2.wait();
        let mon2 = mgr_race.reserve_start(started_snap).unwrap();
        release_io2.wait();
        h2.join().unwrap();
        assert_eq!(mgr_race.snapshot().status, "Starting release update...");

        // Clean finish restores non-busy state.
        let done_snap = UpdateSnapshot {
            supported: true,
            busy: false,
            status: "Updated; ready for the next launch.".to_string(),
            details_json: r#"{"state":"succeeded"}"#.to_string(),
        };
        mgr.finish_if_generation(mon_gen, done_snap.clone(), true);
        mgr_race.finish_if_generation(mon2, done_snap, true);
        assert!(!mgr.snapshot().busy);
        assert!(!mgr_race.snapshot().busy);
        let _ = mgr_refresh2;
    }

    #[test]
    fn resolved_tools_outside_inherited_path_work_in_git_and_detached_helper() {
        let tmp = TempDir::new("u3-isolated-tools");
        let checkout = tmp.0.join("checkout");
        std::fs::create_dir_all(&checkout).unwrap();
        let exe = init_git_checkout(&checkout);

        let real_py = util::which("python3").expect("python3 required on test host");
        let real_git_bin = util::which("git").expect("git required on test host");

        let isolated_dir = tmp.0.join("isolated-tools");
        std::fs::create_dir_all(&isolated_dir).unwrap();
        std::os::unix::fs::symlink(&real_py, isolated_dir.join("python3")).unwrap();
        std::os::unix::fs::symlink(&real_git_bin, isolated_dir.join("git")).unwrap();
        let fake_cargo = isolated_dir.join("cargo");
        std::fs::write(&fake_cargo, b"#!/bin/sh\necho CARGO_OK\n").unwrap();
        std::fs::set_permissions(&fake_cargo, std::fs::Permissions::from_mode(0o755)).unwrap();

        let inherited_path = std::env::var_os("PATH").unwrap_or_default();
        assert!(!std::env::split_paths(&inherited_path).any(|p| p == isolated_dir));

        let find_isolated = |name: &str| {
            let p = isolated_dir.join(name);
            util::is_executable(&p).then_some(p)
        };
        let id = detect_source_context_with(
            Some(checkout.to_str().unwrap()),
            Some(&exe),
            None,
            None,
            &find_isolated,
            &run_git_cmd_with,
        )
        .unwrap();
        assert_eq!(id.git_bin, isolated_dir.join("git"));
        assert_eq!(id.cargo_bin, isolated_dir.join("cargo"));

        // Helper verifies git and cargo resolve inside isolated_dir without mutating parent PATH.
        let iso_str = isolated_dir.display().to_string();
        let status_str = id.status_path.display().to_string();
        std::fs::write(
            &id.update_helper,
            format!(
                r#"#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[sys.argv.index("--source-root") + 1])
log = root / "target/dev-launcher/update.log"
worker = """
import json, os, shutil
from pathlib import Path
cargo = shutil.which("cargo") or ""
git = shutil.which("git") or ""
ok = cargo.startswith({iso:?}) and git.startswith({iso:?})
raw = Path('/proc/self/stat').read_text()
ticks = int(raw[raw.rfind(')') + 2:].split()[19])
p = Path({status:?})
p.write_text(json.dumps({{"state": "succeeded" if ok else "failed", "channel": "release", "stage": "complete" if ok else "error", "message": f"tools={{cargo}},{{git}}; ready for the next launch." if ok else f"missing tools: {{cargo}},{{git}}", "conflicts": [], "backup": None, "operation_id": "op-u3", "pid": os.getpid(), "pid_start_ticks": ticks}}))
"""
with log.open("a") as f:
    p = subprocess.Popen([sys.executable, "-c", worker], stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
print(json.dumps({{"detached_pid": p.pid, "log_path": str(log)}}), flush=True)
"#,
                iso = iso_str,
                status = status_str,
            ),
        )
        .unwrap();

        let (snap, ok) =
            launch_and_monitor_with(&id, UpdateChannel::Release, &read_proc_stat_fs, |_| {});
        assert!(ok, "expected isolated tools to succeed: {snap:?}");
        assert_eq!(std::env::var_os("PATH").unwrap_or_default(), inherited_path);
    }

    #[test]
    fn r1_queued_subscriber_delivery_observes_manager_snapshot_not_stale_clone() {
        let mgr = UpdateManager::default();
        let delivered_snapshots = Arc::new(Mutex::new(Vec::new()));
        let delivered_clone = delivered_snapshots.clone();

        let pending_deliveries = Arc::new(Mutex::new(Vec::new()));
        let pending_clone = pending_deliveries.clone();

        // Simulate subscriber queue: captures callbacks instead of executing immediately
        let mgr_ref = Arc::new(mgr);
        let mgr_for_sub = mgr_ref.clone();
        mgr_ref.set_listener(Some(Arc::new(
            move |_snap: &UpdateSnapshot, toast: Option<(bool, String)>| {
                let delivered = delivered_clone.clone();
                let m = mgr_for_sub.clone();
                let tst = toast.clone();
                let task = Box::new(move || {
                    let current = m.snapshot();
                    delivered.lock().unwrap().push((current.clone(), tst));
                }) as Box<dyn FnOnce() + Send>;
                pending_clone.lock().unwrap().push(task);
            },
        )));

        // Publish busy snapshot
        mgr_ref.publish_if_generation(
            0,
            UpdateSnapshot {
                supported: true,
                busy: true,
                status: "Building update...".to_string(),
                details_json: "{}".to_string(),
            },
        );

        // Later finish update with success
        mgr_ref.finish_if_generation(
            0,
            UpdateSnapshot {
                supported: true,
                busy: false,
                status: "Update complete!".to_string(),
                details_json: "{}".to_string(),
            },
            true,
        );

        // Execute queued tasks in reverse / out-of-order delivery
        let mut tasks: Vec<Box<dyn FnOnce() + Send>> =
            std::mem::take(&mut *pending_deliveries.lock().unwrap());
        assert_eq!(tasks.len(), 2);
        // Execute the first (stale busy) callback NOW, after manager already reached finished state
        let first_callback = tasks.remove(0);
        first_callback();

        // The delivered snapshot must reflect manager().snapshot() (finished/idle), NOT stale busy
        let del = delivered_snapshots.lock().unwrap();
        assert_eq!(del.len(), 1);
        assert!(
            !del[0].0.busy,
            "R1 regression: queued callback must fetch current snapshot, not stale busy"
        );
        assert_eq!(del[0].0.status, "Update complete!");
    }
}
