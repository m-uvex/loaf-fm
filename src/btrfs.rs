use crate::util::{self, which};
use serde_json::json;
use std::path::{Path, PathBuf};
use std::process::Command;

fn binary() -> Result<PathBuf, String> {
    which("btrfs").ok_or_else(|| "btrfs-progs is required to manage Btrfs subvolumes".to_string())
}

fn last_line(text: &str) -> Option<String> {
    text.lines()
        .map(str::trim)
        .rfind(|line| !line.is_empty())
        .map(str::to_string)
}

fn needs_root(error: &str) -> bool {
    let error = error.to_lowercase();
    error.contains("permission")
        || error.contains("not permitted")
        || error.contains("must be root")
        || error.contains("only root")
}

fn run(args: &[&str]) -> Result<String, String> {
    let mut cmd = Command::new(binary()?);
    cmd.args(args);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        Ok(out)
    } else {
        Err(last_line(&err)
            .or_else(|| last_line(&out))
            .unwrap_or_else(|| "The Btrfs operation failed".to_string()))
    }
}

fn elevate(args: &[&str]) -> Result<String, String> {
    let btrfs = binary()?;
    let pkexec = which("pkexec")
        .ok_or_else(|| "pkexec (polkit) is required to change Btrfs subvolumes".to_string())?;
    let mut cmd = Command::new(pkexec);
    cmd.arg(&btrfs).args(args);
    cmd.stdin(std::process::Stdio::null());
    let output = cmd
        .output()
        .map_err(|error| format!("Could not start the Btrfs helper: {error}"))?;
    if output.status.success() {
        return Ok(String::from_utf8_lossy(&output.stdout).to_string());
    }
    let stderr = String::from_utf8_lossy(&output.stderr);
    let stdout = String::from_utf8_lossy(&output.stdout);
    Err(match output.status.code() {
        Some(126) => "Administrator authentication was cancelled.".to_string(),
        Some(127) => "Administrator authentication failed.".to_string(),
        _ => last_line(&stderr)
            .or_else(|| last_line(&stdout))
            .unwrap_or_else(|| "The Btrfs operation failed".to_string()),
    })
}

fn read(args: &[&str]) -> Result<String, String> {
    match run(args) {
        Ok(out) => Ok(out),
        Err(error) if needs_root(&error) => elevate(args),
        Err(error) => Err(error),
    }
}

fn write(args: &[&str]) -> Result<(), String> {
    elevate(args).map(|_| ())
}

fn verify_mount(mount: &str) -> Result<PathBuf, String> {
    let path = PathBuf::from(mount);
    if !path.is_dir() {
        return Err("The Btrfs filesystem is not mounted".to_string());
    }
    let findmnt = which("findmnt")
        .ok_or_else(|| "findmnt is required to inspect the mounted filesystem".to_string())?;
    let output = Command::new(findmnt)
        .args(["--noheadings", "--output", "FSTYPE", "--target"])
        .arg(&path)
        .output()
        .map_err(|error| format!("Could not inspect the mounted filesystem: {error}"))?;
    if !output.status.success() {
        return Err("Could not inspect the mounted filesystem".to_string());
    }
    let fstype = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if fstype != "btrfs" {
        return Err("This drive is not using Btrfs".to_string());
    }
    Ok(path)
}

fn current_subvolume(mount: &Path) -> String {
    let mount = mount.to_string_lossy();
    read(&["subvolume", "show", &mount])
        .ok()
        .and_then(|out| out.lines().next().map(str::trim).map(str::to_string))
        .map(|path| path.trim_matches('/').to_string())
        .unwrap_or_default()
}

fn valid_name(name: &str) -> Result<&str, String> {
    let name = name.trim();
    if name.is_empty() {
        return Err("Enter a name".to_string());
    }
    if name == "." || name == ".." || name.contains('/') {
        return Err("The name can't contain \"/\"".to_string());
    }
    if name.chars().any(char::is_control) || name.len() > 255 {
        return Err("That name is not supported".to_string());
    }
    Ok(name)
}

fn valid_path(path: &str) -> Result<&str, String> {
    let path = path.trim().trim_matches('/');
    if path.is_empty() {
        return Err("Choose a subvolume".to_string());
    }
    if path
        .split('/')
        .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err("That subvolume path is not supported".to_string());
    }
    Ok(path)
}

pub fn subvolumes(mount: &str) -> Result<Vec<serde_json::Value>, String> {
    let mount = verify_mount(mount)?;
    let mount_str = mount.to_string_lossy().to_string();
    let output = read(&["subvolume", "list", "-u", "-g", &mount_str])?;
    let current = current_subvolume(&mount);
    let mut out = Vec::new();
    for line in output.lines() {
        let mut id = String::new();
        let mut uuid = String::new();
        let mut generation = String::new();
        let mut path = String::new();
        let mut parts = line.split_whitespace();
        while let Some(part) = parts.next() {
            match part {
                "ID" => id = parts.next().unwrap_or_default().to_string(),
                "gen" => generation = parts.next().unwrap_or_default().to_string(),
                "uuid" => uuid = parts.next().unwrap_or_default().to_string(),
                "path" => {
                    path = parts.collect::<Vec<_>>().join(" ");
                    break;
                }
                _ => {}
            }
        }
        let path = path.trim_matches('/');
        if path.is_empty() {
            continue;
        }
        let relative = if current.is_empty() {
            path.to_string()
        } else if let Some(rest) = path.strip_prefix(&format!("{current}/")) {
            rest.to_string()
        } else {
            continue;
        };
        if relative.is_empty() {
            continue;
        }
        out.push(json!({
            "id": id,
            "uuid": uuid,
            "generation": generation,
            "path": relative
        }));
    }
    out.sort_by(|a, b| {
        a.get("path")
            .and_then(serde_json::Value::as_str)
            .cmp(&b.get("path").and_then(serde_json::Value::as_str))
    });
    Ok(out)
}

pub fn create(mount: &str, name: &str) -> Result<(), String> {
    let mount = verify_mount(mount)?;
    let name = valid_name(name)?;
    let target = mount.join(name);
    let target = target
        .to_str()
        .ok_or_else(|| "That name is not supported".to_string())?;
    write(&["subvolume", "create", target])
}

pub fn snapshot(mount: &str, source: &str, name: &str) -> Result<(), String> {
    let mount = verify_mount(mount)?;
    let name = valid_name(name)?;
    let source = source.trim();
    let source = if source.is_empty() {
        mount.clone()
    } else {
        mount.join(valid_path(source)?)
    };
    if !source.exists() {
        return Err("The source subvolume is no longer available".to_string());
    }
    let target = mount.join(name);
    let source = source
        .to_str()
        .ok_or_else(|| "That source path is not supported".to_string())?;
    let target = target
        .to_str()
        .ok_or_else(|| "That name is not supported".to_string())?;
    write(&["subvolume", "snapshot", source, target])
}

pub fn remove(mount: &str, path: &str) -> Result<(), String> {
    let mount = verify_mount(mount)?;
    let path = valid_path(path)?;
    let target = mount.join(path);
    let target = target
        .to_str()
        .ok_or_else(|| "That subvolume path is not supported".to_string())?;
    write(&["subvolume", "delete", target])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_stay_inside_the_mounted_root() {
        assert!(valid_name("snapshots").is_ok());
        assert!(valid_name("my snapshot").is_ok());
        assert!(valid_name("").is_err());
        assert!(valid_name(".").is_err());
        assert!(valid_name("..").is_err());
        assert!(valid_name("nested/name").is_err());
        assert!(valid_path("snapshots/today").is_ok());
        assert!(valid_path("/snapshots/today").is_ok());
        assert!(valid_path("").is_err());
        assert!(valid_path("../outside").is_err());
        assert!(valid_path("nested//name").is_err());
    }

    #[test]
    fn missing_mount_is_rejected_before_running_btrfs() {
        let error = subvolumes("/tmp/loaf-missing-btrfs-mount").unwrap_err();
        assert!(error.contains("not mounted"));
    }
}
