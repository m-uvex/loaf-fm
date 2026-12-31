use crate::message::{Message, MessageKey};
use crate::{state, util};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Protocol {
    #[default]
    Smb,
    Webdav,
    Sftp,
    /// FTP, or FTPS when the profile's `ssl` is on.
    Ftp,
}

impl Protocol {
    pub fn as_str(&self) -> &'static str {
        match self {
            Protocol::Smb => "smb",
            Protocol::Webdav => "webdav",
            Protocol::Sftp => "sftp",
            Protocol::Ftp => "ftp",
        }
    }

    pub fn display_name(&self) -> &'static str {
        match self {
            Protocol::Smb => "SMB / CIFS",
            Protocol::Webdav => "WebDAV",
            Protocol::Sftp => "SFTP",
            Protocol::Ftp => "FTP",
        }
    }

    pub fn icon(&self) -> &'static str {
        match self {
            Protocol::Smb => "network",
            Protocol::Webdav => "globe",
            Protocol::Sftp => "terminal-window",
            Protocol::Ftp => "hard-drives",
        }
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct NetworkProfile {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub protocol: Protocol,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub server: String,
    #[serde(default)]
    pub share: String, // SMB share name or WebDAV path (e.g. "/remote.php/webdav")
    #[serde(default)]
    pub username: String,
    #[serde(default)]
    pub domain: String, // SMB domain
    #[serde(default)]
    pub port: Option<u16>,
    #[serde(default = "default_ssl")]
    pub ssl: bool, // WebDAV https (davs://) vs http (dav://)
    #[serde(default)]
    pub remember: bool,
    /// SFTP: "key" signs in with SSH keys (the agent, ~/.ssh/config, or
    /// `key_file`); anything else asks for a password when needed.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub auth: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub key_file: String,
}

impl NetworkProfile {
    pub fn uses_ssh_key(&self) -> bool {
        self.protocol == Protocol::Sftp && self.auth == "key"
    }
}

fn default_ssl() -> bool {
    true
}

#[derive(Clone, Debug, Serialize)]
pub struct NetworkProfileState {
    pub id: String,
    pub protocol: String,
    pub name: String,
    pub server: String,
    pub share: String,
    pub username: String,
    pub domain: String,
    pub port: Option<u16>,
    pub ssl: bool,
    pub auth: String,
    pub key_file: String,
    pub connected: bool,
    pub path: String,
    pub label: String,
    pub icon: String,
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub free_bytes: u64,
    pub total_str: String,
    pub used_str: String,
    pub free_str: String,
    pub percent: f64,
}

#[derive(Debug)]
pub struct MountError {
    pub message: String,
    pub needs_password: bool,
}

impl NetworkProfile {
    pub fn label(&self) -> String {
        if !self.name.trim().is_empty() {
            return self.name.trim().to_string();
        }
        let server = self.server.trim();
        let share = self.share.trim().trim_matches('/');
        if share.is_empty() {
            server.to_string()
        } else {
            format!("{}/{}", server, share)
        }
    }
}

pub fn new_id() -> String {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("{:x}{:x}", nanos, std::process::id())
}

pub fn profiles() -> Vec<NetworkProfile> {
    // Current format.
    if let Some(s) = state::get("networkProfiles") {
        if let Ok(list) = serde_json::from_str::<Vec<NetworkProfile>>(&s) {
            return list
                .into_iter()
                .filter(|p| !p.id.is_empty() && !p.server.trim().is_empty())
                .collect();
        }
    }

    // Older versions stored SMB profiles separately: migrate them.
    if let Some(s) = state::get("smbProfiles") {
        #[derive(Deserialize)]
        struct LegacySmbProfile {
            #[serde(default)]
            id: String,
            #[serde(default)]
            name: String,
            #[serde(default)]
            server: String,
            #[serde(default)]
            share: String,
            #[serde(default)]
            username: String,
            #[serde(default)]
            domain: String,
            #[serde(default)]
            remember: bool,
        }

        if let Ok(legacy_list) = serde_json::from_str::<Vec<LegacySmbProfile>>(&s) {
            let migrated: Vec<NetworkProfile> = legacy_list
                .into_iter()
                .filter(|p| !p.id.is_empty() && !p.server.trim().is_empty())
                .map(|p| NetworkProfile {
                    id: p.id,
                    protocol: Protocol::Smb,
                    name: p.name,
                    server: p.server,
                    share: p.share,
                    username: p.username,
                    domain: p.domain,
                    port: None,
                    ssl: false,
                    remember: p.remember,
                    ..NetworkProfile::default()
                })
                .collect();
            if !migrated.is_empty() {
                save(&migrated);
                return migrated;
            }
        }
    }

    Vec::new()
}

pub fn save(list: &[NetworkProfile]) {
    let json = serde_json::to_string(list).unwrap_or_else(|_| "[]".into());
    state::set("networkProfiles", &json);
    // Older versions still read smbProfiles.
    state::set("smbProfiles", &json);
}

pub fn set_remember(id: &str, remember: bool) {
    let mut list = profiles();
    if let Some(profile) = list.iter_mut().find(|p| p.id == id) {
        if profile.remember != remember {
            profile.remember = remember;
            save(&list);
        }
    }
}

pub(crate) const GVFS_SCHEMA: &str = "org.gnome.keyring.NetworkPassword";

fn secret_tool() -> Option<PathBuf> {
    util::which("secret-tool")
}

pub fn split_server(value: &str) -> (&str, Option<u16>) {
    let value = value.trim();
    if let Some(rest) = value.strip_prefix('[') {
        if let Some((host, tail)) = rest.split_once(']') {
            let port = tail.strip_prefix(':').and_then(|p| p.parse::<u16>().ok());
            return (host, port);
        }
    }
    if let Some((host, port)) = value.rsplit_once(':') {
        if !host.contains(':') {
            if let Ok(port) = port.parse::<u16>() {
                return (host, Some(port));
            }
        }
    }
    (value, None)
}

pub(crate) fn keyring_attributes(profile: &NetworkProfile) -> Vec<String> {
    let (host, host_port) = split_server(&profile.server);
    let port = profile.port.or(host_port);

    match profile.protocol {
        Protocol::Smb => {
            let mut args = vec![
                "xdg:schema".to_string(),
                GVFS_SCHEMA.to_string(),
                "server".to_string(),
                host.to_string(),
                "protocol".to_string(),
                "smb".to_string(),
            ];
            let username = profile.username.trim();
            let domain = profile.domain.trim();
            if !username.is_empty() {
                args.push("user".to_string());
                args.push(username.to_string());
            }
            if !domain.is_empty() {
                args.push("domain".to_string());
                args.push(domain.to_string());
            }
            if let Some(port) = port {
                args.push("port".to_string());
                args.push(port.to_string());
            }
            args
        }
        Protocol::Webdav | Protocol::Sftp | Protocol::Ftp => {
            // GVfs gvfsbackenddav uses protocol "http" for both http and https NetworkPassword lookup
            let proto = match profile.protocol {
                Protocol::Sftp => "sftp",
                Protocol::Ftp => "ftp",
                _ => "http",
            };
            let mut args = vec![
                "xdg:schema".to_string(),
                GVFS_SCHEMA.to_string(),
                "server".to_string(),
                host.to_string(),
                "protocol".to_string(),
                proto.to_string(),
            ];
            let username = profile.username.trim();
            if !username.is_empty() {
                args.push("user".to_string());
                args.push(username.to_string());
            }
            if let Some(port) = port {
                args.push("port".to_string());
                args.push(port.to_string());
            }
            args
        }
    }
}

pub fn saved_password(profile: &NetworkProfile) -> String {
    if profile.username.trim().is_empty() {
        return String::new();
    }
    let Some(tool) = secret_tool() else {
        return String::new();
    };
    let mut cmd = Command::new(tool);
    cmd.arg("lookup");
    cmd.args(keyring_attributes(profile));
    let (ok, out, _) = util::run_capture(cmd, None);
    if ok {
        out.trim_end_matches('\n').to_string()
    } else {
        String::new()
    }
}

pub fn store_password(profile: &NetworkProfile, password: &str) -> bool {
    if profile.username.trim().is_empty() || password.is_empty() {
        return false;
    }
    let Some(tool) = secret_tool() else {
        return false;
    };
    let mut clear = Command::new(&tool);
    clear.arg("clear");
    clear.args(keyring_attributes(profile));
    let _ = util::run_capture(clear, None);
    let label = format!(
        "Loaf: {} share {}",
        profile.protocol.display_name(),
        profile.label()
    );
    let mut cmd = Command::new(tool);
    cmd.args(["store", "--label", &label, "--collection", "default"]);
    cmd.args(keyring_attributes(profile));
    let (ok, _, _) = util::run_capture(cmd, Some(password.as_bytes()));
    ok
}

pub fn clear_password(profile: &NetworkProfile) {
    let Some(tool) = secret_tool() else { return };
    let mut cmd = Command::new(tool);
    cmd.arg("clear");
    cmd.args(keyring_attributes(profile));
    let _ = util::run_capture(cmd, None);
}

fn runtime_dir() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(format!("/run/user/{}", unsafe { libc::getuid() })))
}

fn gvfs_dir() -> PathBuf {
    runtime_dir().join("gvfs")
}

fn encode(value: &str) -> String {
    let mut out = String::new();
    for b in value.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn encode_path(value: &str) -> String {
    value
        .split('/')
        .filter(|part| !part.is_empty())
        .map(encode)
        .collect::<Vec<_>>()
        .join("/")
}

fn format_host_port(raw_host: &str, port: Option<u16>) -> String {
    // Strip characters that could inject URI authority, path, query, or fragment components.
    let host: String = raw_host
        .chars()
        .filter(|&ch| {
            let b = ch as u32;
            b > 0x20 && b < 0x7f && !matches!(ch, '@' | '/' | '?' | '#' | '\\')
        })
        .collect();
    if let Some(p) = port {
        if host.starts_with('[') && host.ends_with(']') {
            format!("{}:{}", host, p)
        } else if host.contains(':') {
            format!("[{}]:{}", host, p)
        } else {
            format!("{}:{}", host, p)
        }
    } else if !host.starts_with('[') && host.contains(':') {
        format!("[{}]", host)
    } else {
        host
    }
}

pub fn uri(profile: &NetworkProfile) -> String {
    let (host, host_port) = split_server(&profile.server);
    let port = profile.port.or(host_port);
    let host_port_str = format_host_port(host, port);

    match profile.protocol {
        Protocol::Smb => {
            let mut userinfo = String::new();
            let domain = profile.domain.trim();
            let username = profile.username.trim();
            if !username.is_empty() {
                if !domain.is_empty() {
                    userinfo.push_str(&encode(domain));
                    userinfo.push(';');
                }
                userinfo.push_str(&encode(username));
                userinfo.push('@');
            }
            let share = encode_path(profile.share.trim());
            if share.is_empty() {
                format!("smb://{}{}/", userinfo, host_port_str)
            } else {
                format!("smb://{}{}/{}", userinfo, host_port_str, share)
            }
        }
        Protocol::Webdav | Protocol::Sftp | Protocol::Ftp => {
            let scheme = match (profile.protocol, profile.ssl) {
                (Protocol::Sftp, _) => "sftp",
                (Protocol::Ftp, true) => "ftps",
                (Protocol::Ftp, false) => "ftp",
                (_, true) => "davs",
                (_, false) => "dav",
            };
            let mut userinfo = String::new();
            let username = profile.username.trim();
            if !username.is_empty() {
                userinfo.push_str(&encode(username));
                userinfo.push('@');
            }
            let mut path = if profile.protocol == Protocol::Webdav {
                profile.share.trim().to_string()
            } else {
                // The mount is the server's root; the folder is opened inside it.
                String::new()
            };
            if !path.is_empty() && !path.starts_with('/') {
                path = format!("/{}", path);
            }
            let encoded_path = encode_path(&path);
            if encoded_path.is_empty() {
                format!("{}://{}{}/", scheme, userinfo, host_port_str)
            } else {
                format!(
                    "{}://{}{}/{}",
                    scheme, userinfo, host_port_str, encoded_path
                )
            }
        }
    }
}

pub(crate) struct SmbMountEntry {
    pub(crate) server: String,
    pub(crate) share: String,
    pub(crate) user: String,
    pub(crate) domain: String,
    pub(crate) port: Option<u16>,
}

fn decode_percent(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = |c: u8| (c as char).to_digit(16);
            if let (Some(h), Some(l)) = (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                out.push((h * 16 + l) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

pub(crate) fn parse_smb_mount_entry(name: &str) -> Option<SmbMountEntry> {
    let rest = name.strip_prefix("smb-share:")?;
    let mut server = String::new();
    let mut share = String::new();
    let mut user = String::new();
    let mut domain = String::new();
    let mut port = None;
    for part in rest.split(',') {
        let Some((key, value)) = part.split_once('=') else {
            continue;
        };
        match key {
            "server" => server = decode_percent(value),
            "share" => share = decode_percent(value),
            "user" => user = decode_percent(value),
            "domain" => domain = decode_percent(value),
            "port" => port = value.parse::<u16>().ok(),
            _ => {}
        }
    }
    if server.is_empty() {
        return None;
    }
    Some(SmbMountEntry {
        server,
        share,
        user,
        domain,
        port,
    })
}

struct DavMountEntry {
    host: String,
    ssl: bool,
    prefix: String,
    user: String,
    port: Option<u16>,
}

fn parse_dav_mount_entry(name: &str) -> Option<DavMountEntry> {
    let rest = name.strip_prefix("dav:")?;
    let mut host = String::new();
    let mut ssl = false;
    let mut prefix = String::new();
    let mut user = String::new();
    let mut port = None;
    for part in rest.split(',') {
        let Some((key, value)) = part.split_once('=') else {
            continue;
        };
        match key {
            "host" => host = value.to_string(),
            "ssl" => ssl = value.eq_ignore_ascii_case("true"),
            "prefix" => prefix = value.to_string(),
            "user" => user = value.to_string(),
            "port" => port = value.parse::<u16>().ok(),
            _ => {}
        }
    }
    if host.is_empty() {
        return None;
    }
    Some(DavMountEntry {
        host,
        ssl,
        prefix,
        user,
        port,
    })
}

struct HostMountEntry {
    host: String,
    user: String,
    port: Option<u16>,
}

/// `sftp:host=h,user=u,port=2222`, or `ftp:` / `ftps:` with the same keys.
fn parse_host_mount_entry(name: &str, protocol: Protocol) -> Option<HostMountEntry> {
    let rest = match protocol {
        Protocol::Sftp => name.strip_prefix("sftp:")?,
        Protocol::Ftp => name
            .strip_prefix("ftp:")
            .or_else(|| name.strip_prefix("ftps:"))?,
        _ => return None,
    };
    let mut entry = HostMountEntry {
        host: String::new(),
        user: String::new(),
        port: None,
    };
    for part in rest.split(',') {
        let Some((key, value)) = part.split_once('=') else {
            continue;
        };
        match key {
            "host" => entry.host = value.to_string(),
            "user" => entry.user = value.to_string(),
            "port" => entry.port = value.parse::<u16>().ok(),
            _ => {}
        }
    }
    (!entry.host.is_empty()).then_some(entry)
}

fn same(a: &str, b: &str) -> bool {
    a.eq_ignore_ascii_case(b)
}

fn normalize_path_prefix(p: &str) -> String {
    let trimmed = p.trim().trim_matches('/');
    if trimmed.is_empty() {
        String::new()
    } else {
        format!("/{}", trimmed)
    }
}

fn unescape_mount_field(s: &str) -> String {
    s.replace("\\040", " ")
        .replace("\\011", "\t")
        .replace("\\012", "\n")
        .replace("\\134", "\\")
}

/// Match an active kernel CIFS/SMB3 mount in `/proc/self/mounts` (e.g. from
/// `/etc/fstab` or `mount -t cifs`) so profiles mounted outside GVfs are also
/// recognized as connected and report disk usage.
fn parse_cifs_mount_line(line: &str, want_host: &str, want_share: &str) -> Option<PathBuf> {
    let mut parts = line.split_whitespace();
    let src = unescape_mount_field(parts.next()?);
    let target = unescape_mount_field(parts.next()?);
    let fstype = parts.next()?;
    if fstype != "cifs" && fstype != "smb3" {
        return None;
    }
    let rest = src.strip_prefix("//")?;
    let (host, share) = rest.split_once('/')?;
    if same(host, want_host) && same(share.trim_matches('/'), want_share) {
        Some(PathBuf::from(target))
    } else {
        None
    }
}

fn kernel_cifs_mount_path(want_host: &str, want_share: &str) -> Option<PathBuf> {
    let mounts = std::fs::read_to_string("/proc/self/mounts").ok()?;
    for line in mounts.lines() {
        if let Some(path) = parse_cifs_mount_line(line, want_host, want_share) {
            if path.is_dir() {
                return Some(path);
            }
        }
    }
    None
}

fn is_remote_filesystem(fstype: &str) -> bool {
    matches!(
        fstype,
        "nfs" | "nfs4" | "cifs" | "smb3" | "smbfs" | "sshfs" | "9p" | "afs" | "ceph" | "glusterfs"
    ) || fstype.starts_with("fuse.")
        && !matches!(fstype, "fuse.ntfs-3g" | "fuse.ntfs" | "fuse.exfat")
}

fn remote_mount_for_path(path: &Path, mounts: &str) -> bool {
    let mut matched: Option<(usize, bool)> = None;
    for line in mounts.lines() {
        let mut fields = line.split_whitespace();
        let (Some(_source), Some(mountpoint), Some(fstype)) =
            (fields.next(), fields.next(), fields.next())
        else {
            continue;
        };
        let mountpoint = PathBuf::from(crate::trash::unescape_mount(mountpoint));
        if path.starts_with(&mountpoint)
            && matched
                .as_ref()
                .is_none_or(|(length, _)| mountpoint.as_os_str().len() >= *length)
        {
            matched = Some((mountpoint.as_os_str().len(), is_remote_filesystem(fstype)));
        }
    }
    matched.is_some_and(|(_, remote)| remote)
}

/// Whether path is on a network or FUSE-backed filesystem.
pub fn is_remote_path(path: &Path) -> bool {
    if path.starts_with(gvfs_dir()) {
        return true;
    }
    std::fs::read_to_string("/proc/self/mounts")
        .map(|mounts| remote_mount_for_path(path, &mounts))
        .unwrap_or(false)
}

/// Where a profile opens: the mount itself, or for SFTP and FTP the folder
/// set on the profile inside it (the mount is the server's root).
pub fn connected_path(profile: &NetworkProfile) -> Option<PathBuf> {
    let root = profile_mount_root(profile)?;
    if matches!(profile.protocol, Protocol::Sftp | Protocol::Ftp) {
        let folder = profile.share.trim().trim_matches('/');
        if !folder.is_empty() {
            let inside = root.join(folder);
            if inside.is_dir() {
                return Some(inside);
            }
        }
    }
    Some(root)
}

fn profile_mount_root(profile: &NetworkProfile) -> Option<PathBuf> {
    let (want_host, host_port) = split_server(&profile.server);
    let want_port = profile.port.or(host_port);
    let want_user = profile.username.trim();

    if let Ok(entries) = std::fs::read_dir(gvfs_dir()) {
        match profile.protocol {
            Protocol::Smb => {
                let want_share = profile.share.trim().trim_matches('/');
                let want_domain = profile.domain.trim();
                for entry in entries.flatten() {
                    let name = entry.file_name().to_string_lossy().to_string();
                    let Some(found) = parse_smb_mount_entry(&name) else {
                        continue;
                    };
                    if !same(&found.server, want_host) {
                        continue;
                    }
                    if found.port != want_port {
                        continue;
                    }
                    if !same(found.share.trim_matches('/'), want_share) {
                        continue;
                    }
                    if !want_user.is_empty()
                        && !found.user.is_empty()
                        && !same(&found.user, want_user)
                    {
                        continue;
                    }
                    if !want_domain.is_empty()
                        && !found.domain.is_empty()
                        && !same(&found.domain, want_domain)
                    {
                        continue;
                    }
                    let path = entry.path();
                    if path.is_dir() {
                        return Some(path);
                    }
                }
            }
            Protocol::Webdav => {
                let want_prefix = normalize_path_prefix(&profile.share);
                for entry in entries.flatten() {
                    let name = entry.file_name().to_string_lossy().to_string();
                    let Some(found) = parse_dav_mount_entry(&name) else {
                        continue;
                    };
                    let found_host = found.host.trim_matches('[').trim_matches(']');
                    let target_host = want_host.trim_matches('[').trim_matches(']');
                    if !same(found_host, target_host) {
                        continue;
                    }
                    if found.ssl != profile.ssl {
                        continue;
                    }
                    if found.port != want_port {
                        continue;
                    }
                    let found_prefix = normalize_path_prefix(&found.prefix);
                    if !same(&found_prefix, &want_prefix) {
                        continue;
                    }
                    if !want_user.is_empty()
                        && !found.user.is_empty()
                        && !same(&found.user, want_user)
                    {
                        continue;
                    }
                    let path = entry.path();
                    if path.is_dir() {
                        return Some(path);
                    }
                }
            }
            Protocol::Sftp | Protocol::Ftp => {
                let default_port = if profile.protocol == Protocol::Sftp {
                    22
                } else {
                    21
                };
                for entry in entries.flatten() {
                    let name = entry.file_name().to_string_lossy().to_string();
                    let Some(found) = parse_host_mount_entry(&name, profile.protocol) else {
                        continue;
                    };
                    let found_host = found.host.trim_matches('[').trim_matches(']');
                    if !same(found_host, want_host.trim_matches('[').trim_matches(']')) {
                        continue;
                    }
                    if found.port.unwrap_or(default_port) != want_port.unwrap_or(default_port) {
                        continue;
                    }
                    if !want_user.is_empty()
                        && !found.user.is_empty()
                        && !same(&found.user, want_user)
                    {
                        continue;
                    }
                    let path = entry.path();
                    if path.is_dir() {
                        return Some(path);
                    }
                }
            }
        }
    }

    if profile.protocol == Protocol::Smb {
        let want_share = profile.share.trim().trim_matches('/');
        if !want_share.is_empty() {
            return kernel_cifs_mount_path(want_host, want_share);
        }
    }
    None
}

/// Extracts a concise display label from a raw GVFS mount directory name
/// (e.g. `smb-share:server=192.168.1.50,share=share3,user=haris` -> `share3`).
pub(crate) fn friendly_gvfs_mount_name(mount_dir: &str) -> Option<String> {
    if let Some(smb) = parse_smb_mount_entry(mount_dir) {
        if !smb.share.trim().is_empty() {
            return Some(smb.share);
        }
        if !smb.server.trim().is_empty() {
            return Some(smb.server);
        }
    }
    for protocol in [Protocol::Sftp, Protocol::Ftp] {
        if let Some(entry) = parse_host_mount_entry(mount_dir, protocol) {
            return Some(entry.host);
        }
    }
    if let Some(dav) = parse_dav_mount_entry(mount_dir) {
        if !dav.host.trim().is_empty() {
            return Some(dav.host);
        }
    }
    None
}

/// If `path` is inside a GVFS mount, returns `(mount_root, friendly_label)`
/// preferring the saved network profile name when available.
pub fn gvfs_mount_for_path(path: &Path) -> Option<(PathBuf, String)> {
    let gvfs = gvfs_dir();
    let rel = path.strip_prefix(&gvfs).ok()?;
    let first = rel.components().next()?;
    let std::path::Component::Normal(mount_os) = first else {
        return None;
    };
    let mount_dir = mount_os.to_string_lossy();
    let mount_root = gvfs.join(first);
    for profile in profiles() {
        if profile_mount_root(&profile).as_ref() == Some(&mount_root) {
            let name = profile.name.trim();
            if !name.is_empty() {
                return Some((mount_root, name.to_string()));
            }
        }
    }
    let label = friendly_gvfs_mount_name(&mount_dir)?;
    Some((mount_root, label))
}

fn run_gio(args: &[String]) -> Result<String, String> {
    let bin = util::which("gio")
        .ok_or_else(|| Message::key(MessageKey::NetworkErrorGioMissing).to_string())?;
    let mut cmd = if let Some(timeout) = util::which("timeout") {
        let mut command = Command::new(timeout);
        command.args(["--kill-after=2", "30"]).arg(bin).args(args);
        command
    } else {
        let mut command = Command::new(bin);
        command.args(args);
        command
    };
    cmd.env("LC_MESSAGES", "C");
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        Ok(out)
    } else {
        let stderr_line = err.lines().map(str::trim).rfind(|line| !line.is_empty());
        let stdout_line = out.lines().map(str::trim).rfind(|line| !line.is_empty());
        let message = stderr_line
            .map(str::to_string)
            .or_else(|| stdout_line.map(str::to_string))
            .unwrap_or_else(|| Message::key(MessageKey::NetworkErrorMountFailed).to_string());
        Err(message)
    }
}

fn needs_password(message: &str) -> bool {
    let lower = message.to_lowercase();
    lower.contains("password")
        || lower.contains("authentication")
        || lower.contains("credential")
        || lower.contains("login")
        || lower.contains("permission denied")
        || lower.contains("access denied")
        || lower.contains("not authorized")
}

pub fn mount(profile: &NetworkProfile) -> Result<String, MountError> {
    let target = uri(profile);
    if let Err(message) = run_gio(&["mount".to_string(), target.clone()]) {
        if !message.to_lowercase().contains("already mounted") {
            return Err(MountError {
                needs_password: needs_password(&message),
                message,
            });
        }
    }
    for _ in 0..25 {
        if let Some(path) = connected_path(profile) {
            return Ok(path.to_string_lossy().to_string());
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    Err(MountError {
        needs_password: false,
        message: Message::key(MessageKey::NetworkErrorFolderNotFound)
            .text(profile.label())
            .to_string(),
    })
}

pub fn unmount(profile: &NetworkProfile) -> Result<(), String> {
    if let Some(path) = connected_path(profile) {
        run_gio(&[
            "mount".to_string(),
            "-u".to_string(),
            path.to_string_lossy().to_string(),
        ])?;
        return Ok(());
    }
    let target = uri(profile);
    match run_gio(&["mount".to_string(), "-u".to_string(), target]) {
        Ok(_) => Ok(()),
        Err(message) if message.to_lowercase().contains("not mounted") => Ok(()),
        Err(message) => Err(message),
    }
}

fn compute_usage(total: u64, free: u64) -> (u64, u64, u64, f64) {
    let (used, free) = space_metrics(total, free);
    let pct = if total > 0 {
        ((used as f64 / total as f64) * 1000.0).round() / 10.0
    } else {
        0.0
    };
    (total, used, free, pct)
}

fn space_metrics(total_bytes: u64, available_bytes: u64) -> (u64, u64) {
    let free_bytes = available_bytes.min(total_bytes);
    (total_bytes.saturating_sub(free_bytes), free_bytes)
}

fn build_state(profile: &NetworkProfile, with_usage: bool) -> NetworkProfileState {
    let path = connected_path(profile);
    let path_str = path
        .as_ref()
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_default();
    let (total_bytes, used_bytes, free_bytes, percent) = if with_usage && !path_str.is_empty() {
        crate::drives::statvfs(&path_str)
            .map(|(t, f)| compute_usage(t, f))
            .unwrap_or((0, 0, 0, 0.0))
    } else {
        (0, 0, 0, 0.0)
    };
    NetworkProfileState {
        id: profile.id.clone(),
        protocol: profile.protocol.as_str().to_string(),
        name: profile.name.clone(),
        server: profile.server.clone(),
        share: profile.share.clone(),
        username: profile.username.clone(),
        domain: profile.domain.clone(),
        port: profile.port,
        ssl: profile.ssl,
        auth: profile.auth.clone(),
        key_file: profile.key_file.clone(),
        connected: path.is_some(),
        path: path_str,
        label: profile.label(),
        icon: profile.protocol.icon().to_string(),
        total_bytes,
        used_bytes,
        free_bytes,
        total_str: if total_bytes > 0 {
            util::format_size(total_bytes)
        } else {
            String::new()
        },
        used_str: if total_bytes > 0 {
            util::format_size(used_bytes)
        } else {
            String::new()
        },
        free_str: if total_bytes > 0 {
            util::format_size(free_bytes)
        } else {
            String::new()
        },
        percent,
    }
}

pub fn state_for(profile: &NetworkProfile) -> NetworkProfileState {
    build_state(profile, false)
}

pub fn state_for_with_usage(profile: &NetworkProfile) -> NetworkProfileState {
    build_state(profile, true)
}

pub fn list_json() -> String {
    let list: Vec<NetworkProfileState> = profiles().iter().map(state_for_with_usage).collect();
    serde_json::to_string(&list).unwrap_or_else(|_| "[]".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remote_path_uses_most_specific_mount() {
        let mounts = concat!(
            "//nas/roms /mnt/nas cifs rw 0 0\n",
            "/dev/sda1 /mnt/nas/local ext4 rw 0 0\n",
        );
        assert!(remote_mount_for_path(Path::new("/mnt/nas/roms"), mounts));
        assert!(!remote_mount_for_path(
            Path::new("/mnt/nas/local/games"),
            mounts
        ));
        assert!(!remote_mount_for_path(Path::new("/mnt/nas-backup"), mounts));
    }

    #[test]
    fn remote_path_unescapes_mount_point() {
        let mounts = "//nas/roms /mnt/NAS\\040Share cifs rw 0 0\n";
        assert!(remote_mount_for_path(
            Path::new("/mnt/NAS Share/games"),
            mounts
        ));
    }

    #[test]
    fn smb_space_metrics_report_used_and_available_bytes() {
        assert_eq!(space_metrics(100, 25), (75, 25));
        assert_eq!(space_metrics(100, 150), (0, 100));
    }

    #[test]
    fn smb_uri_building() {
        let p = NetworkProfile {
            id: "smb1".into(),
            protocol: Protocol::Smb,
            name: "Media".into(),
            server: "nas.local".into(),
            share: "media/movies".into(),
            username: "alice".into(),
            domain: "WORKGROUP".into(),
            port: None,
            ssl: false,
            remember: false,
            ..NetworkProfile::default()
        };
        assert_eq!(uri(&p), "smb://WORKGROUP;alice@nas.local/media/movies");

        let p_port = NetworkProfile {
            port: Some(445),
            ..p.clone()
        };
        assert_eq!(
            uri(&p_port),
            "smb://WORKGROUP;alice@nas.local:445/media/movies"
        );
    }

    #[test]
    fn webdav_uri_building() {
        let p = NetworkProfile {
            id: "dav1".into(),
            protocol: Protocol::Webdav,
            name: "Nextcloud".into(),
            server: "cloud.example.com".into(),
            share: "/remote.php/dav/files/alice/".into(),
            username: "alice".into(),
            domain: String::new(),
            port: None,
            ssl: true,
            remember: false,
            ..NetworkProfile::default()
        };
        assert_eq!(
            uri(&p),
            "davs://alice@cloud.example.com/remote.php/dav/files/alice"
        );

        let p_insecure = NetworkProfile {
            ssl: false,
            port: Some(8080),
            share: "webdav".into(),
            username: String::new(),
            ..p.clone()
        };
        assert_eq!(uri(&p_insecure), "dav://cloud.example.com:8080/webdav");
    }

    #[test]
    fn sftp_and_ftp_uris_point_at_the_server() {
        let p = NetworkProfile {
            id: "s1".into(),
            protocol: Protocol::Sftp,
            name: "Box".into(),
            server: "box.lan".into(),
            share: "/home/alice".into(),
            username: "alice".into(),
            domain: String::new(),
            port: Some(2222),
            ssl: true,
            remember: false,
            ..NetworkProfile::default()
        };
        assert_eq!(uri(&p), "sftp://alice@box.lan:2222/");
        let ftp = NetworkProfile {
            protocol: Protocol::Ftp,
            port: None,
            ssl: false,
            username: String::new(),
            ..p.clone()
        };
        assert_eq!(uri(&ftp), "ftp://box.lan/");
        assert_eq!(uri(&NetworkProfile { ssl: true, ..ftp }), "ftps://box.lan/");
        assert_eq!(keyring_attributes(&p)[5], "sftp");
    }

    #[test]
    fn parses_sftp_and_ftp_mount_names() {
        let e = parse_host_mount_entry("sftp:host=box.lan,user=alice,port=2222", Protocol::Sftp)
            .expect("sftp");
        assert_eq!(
            (e.host.as_str(), e.user.as_str(), e.port),
            ("box.lan", "alice", Some(2222))
        );
        assert!(parse_host_mount_entry("sftp:host=box.lan", Protocol::Ftp).is_none());
        assert!(parse_host_mount_entry("ftps:host=f.example", Protocol::Ftp).is_some());
        assert_eq!(
            friendly_gvfs_mount_name("sftp:host=box.lan,user=alice").as_deref(),
            Some("box.lan")
        );
    }

    #[test]
    fn parse_mount_entries() {
        let smb_entry =
            parse_smb_mount_entry("smb-share:server=nas.local,share=media,user=alice").unwrap();
        assert_eq!(smb_entry.server, "nas.local");
        assert_eq!(smb_entry.share, "media");
        assert_eq!(smb_entry.user, "alice");

        let dav_entry = parse_dav_mount_entry(
            "dav:host=cloud.example.com,ssl=true,prefix=/remote.php/webdav,user=alice",
        )
        .unwrap();
        assert_eq!(dav_entry.host, "cloud.example.com");
        assert!(dav_entry.ssl);
        assert_eq!(dav_entry.prefix, "/remote.php/webdav");
        assert_eq!(dav_entry.user, "alice");
    }

    #[test]
    fn parses_kernel_cifs_mounts_and_usage() {
        let line = "//192.168.99.50/Share1 /mnt/nas/LAN/Share1 cifs rw,relatime 0 0";
        assert_eq!(
            parse_cifs_mount_line(line, "192.168.99.50", "share1"),
            Some(PathBuf::from("/mnt/nas/LAN/Share1"))
        );
        assert_eq!(parse_cifs_mount_line(line, "192.168.1.50", "share1"), None);

        let (total, used, free, pct) = compute_usage(200, 50);
        assert_eq!((total, used, free), (200, 150, 50));
        assert_eq!(pct, 75.0);
        assert_eq!(compute_usage(0, 0).3, 0.0);
    }

    #[test]
    fn friendly_gvfs_mount_name_extracts_share_or_server() {
        assert_eq!(
            friendly_gvfs_mount_name("smb-share:server=192.168.1.50,share=share3,user=haris")
                .as_deref(),
            Some("share3")
        );
        assert_eq!(
            friendly_gvfs_mount_name("smb-share:server=nas.local,share=,user=alice").as_deref(),
            Some("nas.local")
        );
        assert_eq!(friendly_gvfs_mount_name("unrelated-dir"), None);
    }

    #[test]
    fn parse_smb_mount_entry_decodes_percent_escapes() {
        let entry =
            parse_smb_mount_entry("smb-share:server=nas.local,share=My%20Share,user=alice%20b")
                .unwrap();
        assert_eq!(entry.server, "nas.local");
        assert_eq!(entry.share, "My Share");
        assert_eq!(entry.user, "alice b");
    }

    #[test]
    fn uri_sanitizes_host_and_brackets_bare_ipv6() {
        let mut p = NetworkProfile {
            id: "1".into(),
            protocol: Protocol::Smb,
            name: "v6".into(),
            server: "fe80::1".into(),
            share: "docs".into(),
            ..NetworkProfile::default()
        };
        assert_eq!(uri(&p), "smb://[fe80::1]/docs");
        p.server = "evil.local@attacker/path?q#f".into();
        assert_eq!(uri(&p), "smb://evil.localattackerpathqf/docs");
    }
}
