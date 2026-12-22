//! SSH for SFTP drives: the hosts in `~/.ssh/config`, the keys in `~/.ssh`,
//! and putting a chosen key into the SSH agent so GVfs's `ssh` can use it.
//! Nothing here writes to `~/.ssh`.

use crate::util;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

fn ssh_dir() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
        .join(".ssh")
}

/// A `Host` entry from the SSH config that names one machine.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Host {
    pub alias: String,
    pub hostname: String,
    pub user: String,
    pub port: Option<u16>,
    pub identity: String,
}

/// Hosts in `~/.ssh/config` and the files it includes. Wildcard patterns
/// (`Host *`, `Host *.lan`) are rules, not machines, so they're left out.
pub fn config_hosts() -> Vec<Host> {
    let dir = ssh_dir();
    let mut hosts = Vec::new();
    let mut seen = Vec::new();
    read_config(&dir.join("config"), &dir, &mut hosts, &mut seen, 0);
    hosts
}

fn read_config(path: &Path, dir: &Path, hosts: &mut Vec<Host>, seen: &mut Vec<PathBuf>, depth: u8) {
    if depth > 4 || seen.iter().any(|p| p == path) {
        return;
    }
    seen.push(path.to_path_buf());
    let Ok(text) = std::fs::read_to_string(path) else {
        return;
    };
    for (key, value) in config_lines(&text) {
        if key == "include" {
            for pattern in value.split_whitespace() {
                for file in include_files(pattern, dir) {
                    read_config(&file, dir, hosts, seen, depth + 1);
                }
            }
        }
    }
    hosts.extend(parse_hosts(&text));
}

/// `Include` paths: relative ones are inside `~/.ssh`; `*` matches within
/// one folder.
fn include_files(pattern: &str, dir: &Path) -> Vec<PathBuf> {
    let pattern = pattern.trim_matches('"');
    let full = if let Some(rest) = pattern.strip_prefix("~/") {
        dir.parent().unwrap_or(dir).join(rest)
    } else if pattern.starts_with('/') {
        PathBuf::from(pattern)
    } else {
        dir.join(pattern)
    };
    let name = full
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    if !name.contains('*') {
        return vec![full];
    }
    let (prefix, suffix) = name.split_once('*').unwrap_or((&name, ""));
    let Some(parent) = full.parent() else {
        return Vec::new();
    };
    let mut files: Vec<PathBuf> = std::fs::read_dir(parent)
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.file_name()
                .map(|n| n.to_string_lossy())
                .is_some_and(|n| n.starts_with(prefix) && n.ends_with(suffix))
        })
        .collect();
    files.sort();
    files
}

/// `(keyword, value)` pairs, keywords lowercased, comments dropped.
fn config_lines(text: &str) -> impl Iterator<Item = (String, String)> + '_ {
    text.lines().filter_map(|line| {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            return None;
        }
        let (key, value) = line
            .split_once(|c: char| c.is_whitespace() || c == '=')
            .unwrap_or((line, ""));
        let value = value.trim_start_matches(|c: char| c.is_whitespace() || c == '=');
        Some((key.to_lowercase(), value.trim().to_string()))
    })
}

fn parse_hosts(text: &str) -> Vec<Host> {
    let mut hosts: Vec<Host> = Vec::new();
    let mut current: Vec<usize> = Vec::new();
    for (key, value) in config_lines(text) {
        match key.as_str() {
            "host" => {
                current.clear();
                for alias in value.split_whitespace() {
                    let alias = alias.trim_matches('"');
                    if alias.contains(['*', '?', '!']) {
                        continue;
                    }
                    current.push(hosts.len());
                    hosts.push(Host {
                        alias: alias.to_string(),
                        ..Host::default()
                    });
                }
            }
            // A Match block's settings aren't for the hosts above it.
            "match" => current.clear(),
            _ => {
                for &i in &current {
                    let host = &mut hosts[i];
                    // ssh uses the first value it sees for each keyword.
                    match key.as_str() {
                        "hostname" if host.hostname.is_empty() => host.hostname = value.clone(),
                        "user" if host.user.is_empty() => host.user = value.clone(),
                        "port" if host.port.is_none() => host.port = value.parse().ok(),
                        "identityfile" if host.identity.is_empty() => {
                            host.identity = value.trim_matches('"').to_string()
                        }
                        _ => {}
                    }
                }
            }
        }
    }
    hosts
}

/// Private keys in `~/.ssh`: files with a `.pub` next to them.
pub fn keys() -> Vec<PathBuf> {
    let mut keys: Vec<PathBuf> = std::fs::read_dir(ssh_dir())
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "pub"))
        .map(|p| p.with_extension(""))
        .filter(|p| p.is_file())
        .collect();
    keys.sort();
    keys
}

#[derive(Debug, PartialEq)]
pub enum KeyError {
    /// The key is locked and no passphrase was given.
    NeedsPassphrase,
    /// The passphrase given didn't unlock it.
    WrongPassphrase,
    Other(String),
}

impl std::fmt::Display for KeyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            KeyError::NeedsPassphrase => f.write_str("The SSH key needs its passphrase"),
            KeyError::WrongPassphrase => f.write_str("That passphrase didn't unlock the SSH key"),
            KeyError::Other(m) => f.write_str(m),
        }
    }
}

/// The key's fingerprint, as `ssh-add -l` and `ssh-keygen -l` print it.
fn fingerprint(key: &Path) -> Option<String> {
    let public = PathBuf::from(format!("{}.pub", key.display()));
    let target = if public.is_file() {
        public
    } else {
        key.to_path_buf()
    };
    let mut cmd = Command::new(util::which("ssh-keygen")?);
    cmd.arg("-lf").arg(target).stdin(Stdio::null());
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return None;
    }
    out.split_whitespace().nth(1).map(str::to_string)
}

/// Makes sure `key` is in the SSH agent at `sock` (the session's agent when
/// `None`), adding it with `passphrase` when it isn't. The agent keeps it
/// until the session ends; nothing is written to disk.
pub fn ensure_in_agent(
    key: &Path,
    passphrase: Option<&str>,
    sock: Option<&str>,
) -> Result<(), KeyError> {
    if !key.is_file() {
        return Err(KeyError::Other(format!(
            "The SSH key {} doesn't exist anymore",
            key.display()
        )));
    }
    let sock = sock
        .map(str::to_string)
        .or_else(|| std::env::var("SSH_AUTH_SOCK").ok())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| {
            KeyError::Other(
                "No SSH agent is running, so Loaf can't hand it this key. Use the key through ~/.ssh/config instead.".into(),
            )
        })?;
    let ssh_add =
        util::which("ssh-add").ok_or_else(|| KeyError::Other("ssh-add isn't installed".into()))?;
    if let Some(print) = fingerprint(key) {
        let mut cmd = Command::new(&ssh_add);
        cmd.arg("-l")
            .env("SSH_AUTH_SOCK", &sock)
            .stdin(Stdio::null());
        let (_, out, _) = util::run_capture(cmd, None);
        if out.split_whitespace().any(|w| w == print) {
            return Ok(());
        }
    }
    let passphrase = passphrase.filter(|p| !p.is_empty());
    // A locked key with no passphrase yet: ask for it before running ssh-add.
    if passphrase.is_none() && is_locked(key) {
        return Err(KeyError::NeedsPassphrase);
    }
    // ssh-add reads the passphrase through SSH_ASKPASS. The helper prints it
    // from the environment once, then refuses, so a wrong passphrase ends
    // ssh-add instead of being asked for again forever.
    let helper = askpass_helper().map_err(KeyError::Other)?;
    let once = std::env::temp_dir().join(format!(
        "loaf-askpass-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let mut cmd = match util::which("timeout") {
        Some(t) => {
            let mut c = Command::new(t);
            c.arg("20").arg(&ssh_add);
            c
        }
        None => Command::new(&ssh_add),
    };
    cmd.arg(key)
        .env("SSH_AUTH_SOCK", &sock)
        .env("SSH_ASKPASS", &helper)
        .env("SSH_ASKPASS_REQUIRE", "force")
        .env("LOAF_SSH_PASSPHRASE", passphrase.unwrap_or(""))
        .env("LOAF_SSH_ONCE", &once)
        .stdin(Stdio::null());
    if std::env::var_os("DISPLAY").is_none() {
        cmd.env("DISPLAY", ":0");
    }
    let (ok, _, err) = util::run_capture(cmd, None);
    let _ = std::fs::remove_file(&once);
    if ok {
        return Ok(());
    }
    if passphrase.is_some() && is_locked(key) {
        return Err(KeyError::WrongPassphrase);
    }
    let lower = err.to_lowercase();
    if lower.contains("could not open a connection") || lower.contains("communication with agent") {
        return Err(KeyError::Other(
            "Loaf couldn't reach the SSH agent. Use the key through ~/.ssh/config instead.".into(),
        ));
    }
    Err(KeyError::Other(
        err.lines()
            .rfind(|l| !l.trim().is_empty())
            .unwrap_or("ssh-add couldn't add the key")
            .trim()
            .to_string(),
    ))
}

/// Whether the key needs a passphrase: ssh-keygen can't read it with none.
fn is_locked(key: &Path) -> bool {
    let Some(keygen) = util::which("ssh-keygen") else {
        return false;
    };
    let mut cmd = Command::new(keygen);
    cmd.args(["-y", "-P", "", "-f"])
        .arg(key)
        .stdin(Stdio::null());
    !util::run_capture(cmd, None).0
}

/// A tiny script that prints `$LOAF_SSH_PASSPHRASE`, in the runtime folder.
fn askpass_helper() -> Result<PathBuf, String> {
    use std::os::unix::fs::PermissionsExt;
    let dir = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("loaf");
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let path = dir.join("ssh-askpass");
    let script = "#!/bin/sh\n[ -e \"$LOAF_SSH_ONCE\" ] && exit 1\n: > \"$LOAF_SSH_ONCE\"\nprintf '%s\\n' \"$LOAF_SSH_PASSPHRASE\"\n";
    if std::fs::read_to_string(&path).ok().as_deref() != Some(script) {
        std::fs::write(&path, script).map_err(|e| e.to_string())?;
    }
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700))
        .map_err(|e| e.to_string())?;
    Ok(path)
}

/// Hosts and keys for the drive editor.
pub fn info_json() -> String {
    let home = std::env::var("HOME").unwrap_or_default();
    let short = |p: &Path| {
        let s = p.to_string_lossy().into_owned();
        match s.strip_prefix(&home) {
            Some(rest) if !home.is_empty() => format!("~{rest}"),
            _ => s,
        }
    };
    serde_json::json!({
        "hosts": config_hosts().iter().map(|h| serde_json::json!({
            "alias": h.alias,
            "hostname": h.hostname,
            "user": h.user,
            "port": h.port,
            "identity": h.identity,
        })).collect::<Vec<_>>(),
        "keys": keys().iter().map(|k| serde_json::json!({
            "path": k.to_string_lossy(),
            "label": short(k),
        })).collect::<Vec<_>>(),
        "agent": std::env::var("SSH_AUTH_SOCK").is_ok_and(|s| !s.is_empty()),
    })
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_hosts_from_config() {
        let text = "\
# servers
Host lunar srv
    HostName 10.0.0.5
    User musa
    Port 2222
    IdentityFile ~/.ssh/m_uvex

Host *.lan
    User nobody

Host pi
  HostName=raspberrypi.local
  user pi
  HostName ignored.example

Match host x
  User matched
";
        let hosts = parse_hosts(text);
        let aliases: Vec<&str> = hosts.iter().map(|h| h.alias.as_str()).collect();
        assert_eq!(aliases, ["lunar", "srv", "pi"]);
        assert_eq!(hosts[0].hostname, "10.0.0.5");
        assert_eq!(hosts[1].user, "musa");
        assert_eq!(hosts[0].port, Some(2222));
        assert_eq!(hosts[0].identity, "~/.ssh/m_uvex");
        assert_eq!(hosts[2].hostname, "raspberrypi.local");
        assert_eq!(hosts[2].user, "pi");
    }

    #[test]
    fn reads_includes_and_keys() {
        let base = std::env::temp_dir().join(format!("loaf-ssh-test-{}", std::process::id()));
        let dir = base.join(".ssh");
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(dir.join("config.d")).unwrap();
        std::fs::write(
            dir.join("config"),
            "Include config.d/*\nHost main\n  HostName m\n",
        )
        .unwrap();
        std::fs::write(dir.join("config.d/a"), "Host extra\n  User e\n").unwrap();
        let mut hosts = Vec::new();
        read_config(&dir.join("config"), &dir, &mut hosts, &mut Vec::new(), 0);
        let aliases: Vec<&str> = hosts.iter().map(|h| h.alias.as_str()).collect();
        assert_eq!(aliases, ["extra", "main"]);
        let _ = std::fs::remove_dir_all(&base);
    }

    /// Adds keys to a throwaway agent, never the session's.
    #[test]
    fn adds_keys_to_an_agent() {
        let (Some(agent), Some(keygen)) = (util::which("ssh-agent"), util::which("ssh-keygen"))
        else {
            return;
        };
        if util::which("ssh-add").is_none() {
            return;
        }
        let base = std::env::temp_dir().join(format!("loaf-agent-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        let sock = base.join("agent.sock");
        // Stops the agent even when an assertion fails.
        struct Agent(std::process::Child);
        impl Drop for Agent {
            fn drop(&mut self) {
                let _ = self.0.kill();
                let _ = self.0.wait();
            }
        }
        let _agent = Agent(
            Command::new(agent)
                .arg("-D")
                .arg("-a")
                .arg(&sock)
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .unwrap(),
        );
        for _ in 0..50 {
            if sock.exists() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        let make = |name: &str, pass: &str| {
            let path = base.join(name);
            let ok = Command::new(&keygen)
                .args(["-q", "-t", "ed25519", "-N", pass, "-C", "test", "-f"])
                .arg(&path)
                .stdin(Stdio::null())
                .status()
                .unwrap()
                .success();
            assert!(ok);
            path
        };
        let plain = make("plain", "");
        let locked = make("locked", "secret phrase");
        let s = sock.to_str();
        assert_eq!(ensure_in_agent(&plain, None, s), Ok(()));
        assert_eq!(ensure_in_agent(&plain, None, s), Ok(()));
        assert_eq!(
            ensure_in_agent(&locked, None, s),
            Err(KeyError::NeedsPassphrase)
        );
        assert_eq!(
            ensure_in_agent(&locked, Some("wrong"), s),
            Err(KeyError::WrongPassphrase)
        );
        assert_eq!(ensure_in_agent(&locked, Some("secret phrase"), s), Ok(()));
        let _ = std::fs::remove_dir_all(&base);
    }
}
