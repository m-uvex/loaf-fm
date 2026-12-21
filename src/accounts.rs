//! Cloud accounts: the rclone remotes and GNOME Online Accounts Loaf can
//! browse, and adding or removing them without a terminal. rclone services
//! that support it sign in through the browser (OAuth); the rest take a few
//! fields. GNOME accounts are added in GNOME Settings, which only it can do.

use crate::util;
use std::io::{BufRead, BufReader, Read};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;

/// A service an account can be added for.
pub struct Provider {
    pub id: &'static str,
    pub name: &'static str,
    pub icon: &'static str,
    /// Signs in through the browser instead of asking for fields.
    pub oauth: bool,
    /// For the others: (key, label, is_password, rclone extra value).
    pub fields: &'static [Field],
    /// Fixed options passed along, such as the WebDAV vendor.
    pub preset: &'static [(&'static str, &'static str)],
    /// The rclone backend behind it.
    pub backend: &'static str,
    /// What the service calls an app's own credentials.
    pub key_labels: (&'static str, &'static str),
}

pub struct Field {
    pub key: &'static str,
    pub label: &'static str,
    pub password: bool,
    pub required: bool,
}

const fn f(key: &'static str, label: &'static str, password: bool, required: bool) -> Field {
    Field {
        key,
        label,
        password,
        required,
    }
}

const fn oauth(id: &'static str, name: &'static str, icon: &'static str) -> Provider {
    Provider {
        id,
        name,
        icon,
        oauth: true,
        fields: &[],
        preset: &[],
        backend: id,
        key_labels: ("Client ID", "Client secret"),
    }
}

pub const PROVIDERS: &[Provider] = &[
    oauth("drive", "Google Drive", "google-drive-logo"),
    oauth("gphotos", "Google Photos", "image"),
    oauth("onedrive", "OneDrive", "cloud"),
    Provider {
        key_labels: ("App key", "App secret"),
        ..oauth("dropbox", "Dropbox", "dropbox-logo")
    },
    oauth("box", "Box", "cube"),
    oauth("pcloud", "pCloud", "cloud"),
    oauth("yandex", "Yandex Disk", "cloud"),
    Provider {
        id: "nextcloud",
        name: "Nextcloud",
        icon: "cloud",
        oauth: false,
        fields: &[
            f("url", "Server address", false, true),
            f("user", "Username", false, true),
            f("pass", "App password", true, true),
        ],
        preset: &[("vendor", "nextcloud")],
        backend: "webdav",
        key_labels: ("", ""),
    },
];

pub fn provider(id: &str) -> Option<&'static Provider> {
    PROVIDERS.iter().find(|p| p.id == id)
}

pub fn providers_json() -> String {
    serde_json::Value::Array(
        PROVIDERS
            .iter()
            .map(|p| {
                serde_json::json!({
                    "id": p.id,
                    "name": p.name,
                    "icon": p.icon,
                    "oauth": p.oauth,
                    "keyLabels": [p.key_labels.0, p.key_labels.1],
                    "help": format!("https://rclone.org/{}/", p.backend),
                    "fields": p.fields.iter().map(|f| serde_json::json!({
                        "key": f.key,
                        "label": f.label,
                        "password": f.password,
                        "required": f.required,
                    })).collect::<Vec<_>>(),
                })
            })
            .collect(),
    )
    .to_string()
}

fn rclone() -> Result<std::path::PathBuf, String> {
    util::which("rclone").ok_or_else(|| "rclone isn't installed".to_string())
}

/// A remote name made from the service name, not taken yet: "Google Drive",
/// then "Google Drive 2".
pub fn free_name(base: &str) -> String {
    let taken = crate::rclone::list_remotes();
    let clean: String = base
        .chars()
        .map(|c| {
            if c.is_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                ' '
            }
        })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let clean = if clean.is_empty() {
        "Cloud".to_string()
    } else {
        clean
    };
    let taken_has = |n: &str| taken.iter().any(|t| t.trim_end_matches(':') == n);
    if !taken_has(&clean) {
        return clean;
    }
    (2..)
        .map(|i| format!("{clean} {i}"))
        .find(|n| !taken_has(n))
        .unwrap_or(clean)
}

/// The sign-in in progress, so it can be cancelled.
static SIGN_IN: Mutex<Option<Child>> = Mutex::new(None);

pub fn cancel_sign_in() {
    if let Some(mut child) = util::lock(&SIGN_IN).take() {
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// Signs in to an OAuth service: rclone serves the sign-in on localhost,
/// `open_url` gets the page to show in the browser, and the account is
/// created once the person allows access. Returns the new remote's name.
pub fn add_oauth(
    provider_id: &str,
    client: Option<(String, String)>,
    open_url: impl Fn(String) + Send + 'static,
) -> Result<String, String> {
    let p = provider(provider_id)
        .filter(|p| p.oauth)
        .ok_or("Unknown service")?;
    cancel_sign_in();
    let mut cmd = Command::new(rclone()?);
    cmd.args(["authorize", p.backend]);
    if let Some((id, secret)) = &client {
        cmd.arg(id).arg(secret);
    }
    let mut child = cmd
        .arg("--auth-no-open-browser")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;
    let stderr = child.stderr.take();
    let mut stdout = child.stdout.take();
    *util::lock(&SIGN_IN) = Some(child);
    // The sign-in address comes on stderr; the token on stdout at the end.
    let errors = std::thread::spawn(move || {
        let mut seen = String::new();
        if let Some(err) = stderr {
            for line in BufReader::new(err).lines().map_while(Result::ok) {
                if let Some(url) = sign_in_url(&line) {
                    open_url(url);
                }
                seen.push_str(&line);
                seen.push('\n');
            }
        }
        seen
    });
    let mut out = String::new();
    if let Some(o) = stdout.as_mut() {
        let _ = o.read_to_string(&mut out);
    }
    let log = errors.join().unwrap_or_default();
    let finished = util::lock(&SIGN_IN).take();
    let Some(mut child) = finished else {
        return Err("Signing in was cancelled".into());
    };
    let status = child.wait().map_err(|e| e.to_string())?;
    let Some(token) = pasted_token(&out) else {
        return Err(if status.success() {
            "The service sent no sign-in token".into()
        } else {
            last_error(&log)
        });
    };
    add_with_token(provider_id, &token, client)
}

/// Adds an OAuth account from a token made elsewhere (`rclone authorize`
/// on another machine), with the app's own credentials when given.
pub fn add_with_token(
    provider_id: &str,
    token: &str,
    client: Option<(String, String)>,
) -> Result<String, String> {
    let p = provider(provider_id)
        .filter(|p| p.oauth)
        .ok_or("Unknown service")?;
    let token = token.trim();
    if serde_json::from_str::<serde_json::Value>(token).is_err() {
        return Err(
            "That doesn't look like an rclone token. It starts with {\"access_token\"".into(),
        );
    }
    let mut options = vec![("token".to_string(), token.to_string())];
    if let Some((id, secret)) = client {
        options.push(("client_id".into(), id));
        options.push(("client_secret".into(), secret));
    }
    let name = free_name(p.name);
    create(&name, p.backend, &options)?;
    Ok(name)
}

/// The app's own credentials from the dialog, when both were typed.
pub fn client_from(values: &serde_json::Value) -> Option<(String, String)> {
    let get = |k: &str| {
        values
            .get(k)
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_string)
    };
    Some((get("client_id")?, get("client_secret")?))
}

/// Runs rclone's own setup for a service in a terminal, for when browser
/// sign-in from Loaf doesn't work out. Returns the name it will save under.
pub fn add_in_terminal(provider_id: &str) -> Result<String, String> {
    let p = provider(provider_id).ok_or("Unknown service")?;
    let bin = rclone()?;
    let (term, prefix) = crate::apps::preferred_terminal_command().ok_or_else(|| {
        crate::message::Message::key(crate::message::MessageKey::NotifyNoTerminal).to_string()
    })?;
    let name = free_name(p.name);
    Command::new(term)
        .args(prefix)
        .arg(bin)
        .args(["config", "create", &name, p.backend, "--all"])
        .spawn()
        .map_err(|e| e.to_string())?;
    Ok(name)
}

/// The sign-in page in a line rclone printed.
fn sign_in_url(line: &str) -> Option<String> {
    let start = line.find("http://127.0.0.1:")?;
    let url = line[start..]
        .split_whitespace()
        .next()?
        .trim_end_matches(['"', '\'', '.', ',']);
    // rclone also names its redirect address, which is not the page to open.
    url.contains("/auth?").then(|| url.to_string())
}

/// The token between rclone's paste markers.
fn pasted_token(out: &str) -> Option<String> {
    let start = out.find("--->")? + 4;
    let end = out[start..].find("<---")? + start;
    let token = out[start..end].trim();
    (!token.is_empty()).then(|| token.to_string())
}

fn last_error(log: &str) -> String {
    log.lines()
        .rev()
        .find(|l| l.contains("ERROR") || l.contains("Failed") || l.contains("failed"))
        .or_else(|| log.lines().rfind(|l| !l.trim().is_empty()))
        .map(|l| {
            l.split_once(": ")
                .map(|(_, m)| m)
                .unwrap_or(l)
                .trim()
                .to_string()
        })
        .unwrap_or_else(|| "Signing in didn't finish".into())
}

/// Adds an account from typed fields (WebDAV, Nextcloud, SFTP).
pub fn add_with_fields(provider_id: &str, values: &serde_json::Value) -> Result<String, String> {
    let p = provider(provider_id)
        .filter(|p| !p.oauth)
        .ok_or("Unknown service")?;
    let mut options: Vec<(String, String)> = p
        .preset
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    for field in p.fields {
        let value = values
            .get(field.key)
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        if value.is_empty() {
            if field.required {
                return Err(format!("{} is needed", field.label));
            }
            continue;
        }
        options.push((field.key.to_string(), value));
    }
    let name = free_name(
        values
            .get("name")
            .and_then(|v| v.as_str())
            .filter(|n| !n.trim().is_empty())
            .unwrap_or(p.name),
    );
    create(&name, p.backend, &options)?;
    Ok(name)
}

/// Creates a remote, answering any follow-up questions (such as which
/// OneDrive to use) with rclone's own default.
fn create(name: &str, backend: &str, options: &[(String, String)]) -> Result<(), String> {
    let bin = rclone()?;
    let mut pairs: Vec<String> = options.iter().map(|(k, v)| format!("{k}={v}")).collect();
    let own_client = options.iter().any(|(k, _)| k == "client_id");
    // A token is already there: don't sign in again.
    if options.iter().any(|(k, _)| k == "token") {
        pairs.push("config_refresh_token=false".into());
    }
    let mut cmd = Command::new(&bin);
    cmd.args([
        "config",
        "create",
        "--non-interactive",
        "--obscure",
        name,
        backend,
    ])
    .args(&pairs);
    let mut reply = run_json(cmd)?;
    for _ in 0..12 {
        let state = reply.get("State").and_then(|s| s.as_str()).unwrap_or("");
        if state.is_empty() {
            return Ok(());
        }
        let error = reply.get("Error").and_then(|e| e.as_str()).unwrap_or("");
        if !error.is_empty() {
            let _ = delete(name);
            return Err(error.to_string());
        }
        let answer = answer_for(reply.get("Option"), own_client);
        let mut cmd = Command::new(&bin);
        cmd.args(["config", "update", "--non-interactive", "--continue", name])
            .args(["--state", state, "--result", &answer])
            .args(&pairs);
        reply = run_json(cmd)?;
    }
    let _ = delete(name);
    Err("rclone kept asking questions".into())
}

/// How Loaf answers rclone's follow-up questions: keep the token it has,
/// keep rclone's shared app when no own one was given (the sign-in already
/// used it), and take the default for everything else.
fn answer_for(option: Option<&serde_json::Value>, own_client: bool) -> String {
    match option.and_then(|o| o.get("Name")).and_then(|n| n.as_str()) {
        Some("config_refresh_token") => "false".into(),
        Some("config_shared_client_id") if !own_client => "true".into(),
        _ => default_answer(option),
    }
}

/// The answer someone accepting every default would give.
fn default_answer(option: Option<&serde_json::Value>) -> String {
    let Some(option) = option else {
        return String::new();
    };
    let value = |v: &serde_json::Value| match v {
        serde_json::Value::String(s) => s.clone(),
        serde_json::Value::Null => String::new(),
        other => other.to_string(),
    };
    match option.get("Default").map(value).filter(|d| !d.is_empty()) {
        Some(d) => d,
        None => option
            .get("Examples")
            .and_then(|e| e.get(0))
            .and_then(|e| e.get("Value"))
            .map(value)
            .unwrap_or_default(),
    }
}

fn run_json(cmd: Command) -> Result<serde_json::Value, String> {
    let (ok, out, err) = util::run_capture(cmd, None);
    if !ok {
        return Err(last_error(&err));
    }
    let start = out.find('{').unwrap_or(out.len());
    Ok(serde_json::from_str(&out[start..]).unwrap_or(serde_json::json!({ "State": "" })))
}

/// Removes an rclone remote, unmounting it first.
pub fn delete(name: &str) -> Result<(), String> {
    let _ = crate::rclone::unmount_remote(name);
    let mut cmd = Command::new(rclone()?);
    cmd.args(["config", "delete", name]);
    let (ok, _, err) = util::run_capture(cmd, None);
    if ok {
        Ok(())
    } else {
        Err(last_error(&err))
    }
}

/// A GNOME Online Account.
#[derive(Clone, Debug, PartialEq)]
pub struct GnomeAccount {
    pub path: String,
    pub provider: String,
    pub provider_name: String,
    pub identity: String,
    /// The account's files, such as `google-drive://me@gmail.com/`.
    pub files_uri: String,
    pub needs_attention: bool,
}

/// Every GNOME Online Account, from its daemon over D-Bus.
pub fn gnome_accounts() -> Vec<GnomeAccount> {
    let Some(busctl) = util::which("busctl") else {
        return Vec::new();
    };
    let mut cmd = Command::new(busctl);
    cmd.args([
        "--user",
        "--json=short",
        "call",
        "org.gnome.OnlineAccounts",
        "/org/gnome/OnlineAccounts",
        "org.freedesktop.DBus.ObjectManager",
        "GetManagedObjects",
    ]);
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return Vec::new();
    }
    parse_gnome_accounts(&out)
}

fn parse_gnome_accounts(json: &str) -> Vec<GnomeAccount> {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(json) else {
        return Vec::new();
    };
    let Some(objects) = v
        .get("data")
        .and_then(|d| d.get(0))
        .and_then(|o| o.as_object())
    else {
        return Vec::new();
    };
    let prop = |iface: &serde_json::Value, key: &str| -> serde_json::Value {
        iface
            .get(key)
            .and_then(|p| p.get("data"))
            .cloned()
            .unwrap_or_default()
    };
    let mut accounts: Vec<GnomeAccount> = objects
        .iter()
        .filter_map(|(path, ifaces)| {
            let account = ifaces.get("org.gnome.OnlineAccounts.Account")?;
            let text = |k: &str| prop(account, k).as_str().unwrap_or("").to_string();
            let files_on = !prop(account, "FilesDisabled").as_bool().unwrap_or(true);
            let files_uri = ifaces
                .get("org.gnome.OnlineAccounts.Files")
                .filter(|_| files_on)
                .map(|files| prop(files, "Uri").as_str().unwrap_or("").to_string())
                .unwrap_or_default();
            let identity = match text("PresentationIdentity") {
                s if s.is_empty() => text("Identity"),
                s => s,
            };
            Some(GnomeAccount {
                path: path.clone(),
                provider: text("ProviderType"),
                provider_name: text("ProviderName"),
                identity,
                files_uri,
                needs_attention: prop(account, "AttentionNeeded").as_bool().unwrap_or(false),
            })
        })
        .collect();
    accounts.sort_by(|a, b| {
        a.provider_name
            .cmp(&b.provider_name)
            .then(a.identity.cmp(&b.identity))
    });
    accounts
}

fn is_account_path(path: &str) -> bool {
    path.strip_prefix("/org/gnome/OnlineAccounts/Accounts/")
        .is_some_and(|rest| {
            !rest.is_empty() && rest.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        })
}

/// Removes a GNOME account (it disappears from GNOME Settings too).
pub fn remove_gnome_account(path: &str) -> Result<(), String> {
    if !is_account_path(path) {
        return Err("Unknown account".into());
    }
    let busctl = util::which("busctl").ok_or("busctl not found")?;
    let mut cmd = Command::new(busctl);
    cmd.args([
        "--user",
        "call",
        "org.gnome.OnlineAccounts",
        path,
        "org.gnome.OnlineAccounts.Account",
        "Remove",
    ]);
    let (ok, _, err) = util::run_capture(cmd, None);
    if ok {
        Ok(())
    } else {
        Err(err.trim().to_string())
    }
}

/// GNOME Settings at Online Accounts, the only place GNOME accounts are added.
pub fn open_gnome_settings() -> Result<(), String> {
    let bin = util::which("gnome-control-center")
        .ok_or("GNOME Settings isn't installed, so GNOME accounts can't be added")?;
    Command::new(bin)
        .arg("online-accounts")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn gnome_available() -> bool {
    util::which("gnome-control-center").is_some() && util::which("busctl").is_some()
}

/// Mounts a GNOME account's files with GVfs and returns their folder.
pub fn mount_gnome_files(uri: &str) -> Result<String, String> {
    if !uri.contains("://") || uri.starts_with('-') {
        return Err("This account has no files".into());
    }
    let gio = util::which("gio").ok_or("gio not found")?;
    let mut cmd = Command::new(&gio);
    cmd.args(["mount", uri]);
    let (ok, _, err) = util::run_capture(cmd, None);
    if !ok && !err.contains("already mounted") {
        return Err(err.trim().trim_start_matches("gio: ").to_string());
    }
    let mut cmd = Command::new(&gio);
    cmd.args(["info", uri]);
    let (_, out, _) = util::run_capture(cmd, None);
    out.lines()
        .find_map(|l| l.strip_prefix("local path: "))
        .map(|p| p.trim().to_string())
        .ok_or_else(|| "The account's files have no local folder".into())
}

/// Everything for the accounts dialog: both kinds of account and whether
/// each way of adding them is there.
pub fn accounts_json() -> String {
    let rclone_installed = util::which("rclone").is_some();
    let drives = if rclone_installed {
        crate::rclone::to_drives()
    } else {
        Vec::new()
    };
    let rclone: Vec<serde_json::Value> = drives
        .iter()
        .map(|d| {
            let name = crate::rclone::parse_device(&d.device).unwrap_or_default();
            serde_json::json!({
                "source": "rclone",
                "id": name,
                "name": name,
                "service": d.model,
                "icon": d.icon,
                "device": d.device,
                "mounted": d.is_mounted,
                "path": d.mount_point,
            })
        })
        .collect();
    let gnome: Vec<serde_json::Value> = gnome_accounts()
        .into_iter()
        .map(|a| {
            serde_json::json!({
                "source": "gnome",
                "id": a.path,
                "name": a.identity,
                "service": a.provider_name,
                "icon": if a.provider == "google" { "google-logo" } else { "cloud" },
                "files": a.files_uri,
                "attention": a.needs_attention,
            })
        })
        .collect();
    serde_json::json!({
        "rclone": rclone_installed,
        "gnome": gnome_available(),
        "accounts": rclone.into_iter().chain(gnome).collect::<Vec<_>>(),
    })
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_rclone_sign_in_output() {
        let line = "NOTICE: If your browser doesn't open automatically go to the following link: http://127.0.0.1:53682/auth?state=abc";
        assert_eq!(
            sign_in_url(line).as_deref(),
            Some("http://127.0.0.1:53682/auth?state=abc")
        );
        assert!(sign_in_url("NOTICE: Waiting for code...").is_none());
        let redirect = r#"NOTICE: Make sure your Redirect URL is set to "http://127.0.0.1:53682/" in your custom config."#;
        assert!(sign_in_url(redirect).is_none());
        assert_eq!(
            sign_in_url("2026/12/21 18:00:29 NOTICE: Please go to the following link: http://127.0.0.1:53682/auth?state=x").as_deref(),
            Some("http://127.0.0.1:53682/auth?state=x")
        );
        let out = "Paste the following into your remote machine --->\n{\"access_token\":\"x\"}\n<---End paste\n";
        assert_eq!(
            pasted_token(out).as_deref(),
            Some("{\"access_token\":\"x\"}")
        );
        assert!(pasted_token("nothing").is_none());
    }

    #[test]
    fn answers_questions_with_defaults() {
        let q = serde_json::json!({"Default": true, "Examples": [{"Value": "false"}]});
        assert_eq!(default_answer(Some(&q)), "true");
        let q = serde_json::json!({"Default": "", "Examples": [{"Value": "b!123"}]});
        assert_eq!(default_answer(Some(&q)), "b!123");
        assert_eq!(default_answer(None), "");
        let q = serde_json::json!({"Name": "config_shared_client_id", "Default": false});
        assert_eq!(answer_for(Some(&q), false), "true");
        assert_eq!(answer_for(Some(&q), true), "false");
        let q = serde_json::json!({"Name": "config_refresh_token", "Default": true});
        assert_eq!(answer_for(Some(&q), false), "false");
        assert!(add_with_token("drive", "not a token", None).is_err());
        assert!(provider("webdav").is_none() && provider("sftp").is_none());
    }

    #[test]
    fn reads_gnome_accounts_from_busctl() {
        let json = r#"{"type":"a{oa{sa{sv}}}","data":[{
            "/org/gnome/OnlineAccounts/Accounts/account_1_0":{
                "org.gnome.OnlineAccounts.Account":{
                    "ProviderType":{"type":"s","data":"google"},
                    "ProviderName":{"type":"s","data":"Google"},
                    "Identity":{"type":"s","data":"me@gmail.com"},
                    "PresentationIdentity":{"type":"s","data":"me@gmail.com"},
                    "FilesDisabled":{"type":"b","data":false},
                    "AttentionNeeded":{"type":"b","data":false}},
                "org.gnome.OnlineAccounts.Files":{
                    "Uri":{"type":"s","data":"google-drive://me@gmail.com/"}}},
            "/org/gnome/OnlineAccounts/Manager":{}}]}"#;
        let accounts = parse_gnome_accounts(json);
        assert_eq!(accounts.len(), 1);
        assert_eq!(accounts[0].provider, "google");
        assert_eq!(accounts[0].identity, "me@gmail.com");
        assert_eq!(accounts[0].files_uri, "google-drive://me@gmail.com/");
        assert!(parse_gnome_accounts("nope").is_empty());
    }

    #[test]
    fn only_accepts_real_account_paths() {
        assert!(is_account_path(
            "/org/gnome/OnlineAccounts/Accounts/account_1_0"
        ));
        assert!(!is_account_path("/org/gnome/OnlineAccounts/Manager"));
        assert!(!is_account_path("/org/gnome/OnlineAccounts/Accounts/../x"));
    }

    #[test]
    fn needs_required_fields() {
        let err = add_with_fields("nextcloud", &serde_json::json!({"user": "a"}));
        assert!(err.is_err());
    }
}
