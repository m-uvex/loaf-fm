//! Git integration: for a folder inside a git repository, the branch, how
//! far it is from its upstream, and the status of each item in the folder.
//! Runs the `git` command; does nothing outside a repository.

use crate::util;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Command;

/// The repository root holding `dir`, found by looking for `.git` upward.
/// Phone and network mounts are skipped: probing them is slow.
pub fn repo_root(dir: &Path) -> Option<PathBuf> {
    if let Some(runtime) = std::env::var_os("XDG_RUNTIME_DIR") {
        if dir.starts_with(runtime) {
            return None;
        }
    }
    if dir.starts_with(util::home().join("Nectarlink")) {
        return None;
    }
    dir.ancestors()
        .find(|d| d.join(".git").exists())
        .map(Path::to_path_buf)
}

fn git(dir: &Path) -> Option<Command> {
    let mut cmd = Command::new(util::which("git")?);
    cmd.arg("-C")
        .arg(dir)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_OPTIONAL_LOCKS", "0");
    Some(cmd)
}

/// One letter per item: `M` changed, `A` new (added or untracked), `D`
/// deleted, `U` conflicted, `I` ignored. A folder takes the strongest status
/// of anything inside it.
fn letter(xy: &str) -> char {
    let b = xy.as_bytes();
    let (x, y) = (
        b.first().copied().unwrap_or(b' '),
        b.get(1).copied().unwrap_or(b' '),
    );
    match (x, y) {
        (b'!', _) => 'I',
        (b'U', _) | (_, b'U') | (b'A', b'A') | (b'D', b'D') => 'U',
        (b'?', _) | (b'A', _) => 'A',
        (b'D', _) | (_, b'D') => 'D',
        _ => 'M',
    }
}

fn rank(c: char) -> u8 {
    match c {
        'U' => 5,
        'D' => 4,
        'M' => 3,
        'A' => 2,
        _ => 1,
    }
}

#[derive(Debug, Default, PartialEq)]
struct Status {
    branch: String,
    upstream: bool,
    ahead: u32,
    behind: u32,
    changed: u32,
    files: BTreeMap<String, char>,
}

/// Parses `git status --porcelain=v1 -z -b --ignored` for the folder whose
/// path inside the repository is `prefix` (empty or ending in `/`).
fn parse_status(out: &str, prefix: &str) -> Status {
    let mut status = Status::default();
    let mut fields = out.split('\0');
    while let Some(field) = fields.next() {
        if let Some(head) = field.strip_prefix("## ") {
            parse_branch(head, &mut status);
            continue;
        }
        if field.len() < 4 {
            continue;
        }
        let (xy, path) = (&field[..2], &field[3..]);
        if xy.starts_with('R') || xy.starts_with('C') {
            // Renames and copies carry the old path in the next field.
            fields.next();
        }
        let c = letter(xy);
        if c != 'I' {
            status.changed += 1;
        }
        let Some(rest) = path.strip_prefix(prefix) else {
            continue;
        };
        let name = rest.split('/').next().unwrap_or("");
        if name.is_empty() {
            continue;
        }
        let slot = status.files.entry(name.to_string()).or_insert(c);
        if rank(c) > rank(*slot) {
            *slot = c;
        }
    }
    status
}

/// `main...origin/main [ahead 1, behind 2]`, `HEAD (no branch)` or
/// `No commits yet on main`.
fn parse_branch(head: &str, status: &mut Status) {
    let head = head.strip_prefix("No commits yet on ").unwrap_or(head);
    let (names, counts) = match head.split_once(" [") {
        Some((n, c)) => (n, c.trim_end_matches(']')),
        None => (head, ""),
    };
    match names.split_once("...") {
        Some((branch, _)) => {
            status.branch = branch.to_string();
            status.upstream = true;
        }
        None => status.branch = names.to_string(),
    }
    if status.branch.starts_with("HEAD") {
        status.branch = "Detached".into();
    }
    for part in counts.split(", ") {
        if let Some(n) = part.strip_prefix("ahead ") {
            status.ahead = n.parse().unwrap_or(0);
        } else if let Some(n) = part.strip_prefix("behind ") {
            status.behind = n.parse().unwrap_or(0);
        }
    }
}

/// The web page of a remote URL: `git@github.com:o/r.git`,
/// `ssh://git@host/o/r` and `https://host/o/r.git` all become
/// `https://host/o/r`. None for local paths and unknown schemes.
fn web_url(remote: &str) -> Option<String> {
    let remote = remote.trim();
    let rest = if let Some(r) = remote
        .strip_prefix("https://")
        .or_else(|| remote.strip_prefix("http://"))
    {
        r.to_string()
    } else if let Some(r) = remote
        .strip_prefix("ssh://")
        .or_else(|| remote.strip_prefix("git://"))
    {
        r.to_string()
    } else if !remote.contains("://") && remote.contains(':') && !remote.starts_with('/') {
        // scp-like: user@host:owner/repo
        remote.replacen(':', "/", 1)
    } else {
        return None;
    };
    let rest = rest.rsplit_once('@').map(|(_, r)| r).unwrap_or(&rest);
    let (host, path) = rest.split_once('/')?;
    let host = host.split(':').next()?; // drop an ssh port
    let path = path.trim_end_matches('/').trim_end_matches(".git");
    if host.is_empty() || path.is_empty() {
        return None;
    }
    Some(format!("https://{host}/{path}"))
}

/// What to call the remote's site in menus: "GitHub", "GitLab", ...
fn host_name(web: &str) -> &'static str {
    let host = web
        .trim_start_matches("https://")
        .split('/')
        .next()
        .unwrap_or("");
    if host == "github.com" {
        "GitHub"
    } else if host.contains("gitlab") {
        "GitLab"
    } else if host == "codeberg.org" {
        "Codeberg"
    } else if host == "bitbucket.org" {
        "Bitbucket"
    } else {
        ""
    }
}

/// The repository's `origin` remote, or its first one.
fn remote_name(root: &Path) -> Option<String> {
    let mut cmd = git(root)?;
    cmd.args(["remote"]);
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return None;
    }
    let remotes: Vec<&str> = out
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if remotes.contains(&"origin") {
        Some("origin".into())
    } else {
        remotes.first().map(|r| r.to_string())
    }
}

/// The web page of that remote.
fn remote_web(root: &Path, name: &str) -> Option<String> {
    let mut cmd = git(root)?;
    cmd.args(["remote", "get-url", name]);
    let (ok, out, _) = util::run_capture(cmd, None);
    ok.then(|| web_url(&out)).flatten()
}

/// Clones `url` into a new folder inside `dest` and returns its path.
pub fn clone(url: &str, dest: &str) -> Result<String, String> {
    let url = url.trim();
    if url.is_empty() || url.starts_with('-') {
        return Err("Enter a repository address".into());
    }
    let name = url
        .trim_end_matches('/')
        .trim_end_matches(".git")
        .rsplit(['/', ':'])
        .next()
        .filter(|n| !n.is_empty() && *n != "." && *n != "..")
        .ok_or("Can't tell the repository's name from that address")?;
    let target = Path::new(dest).join(name);
    if target.exists() {
        return Err(format!("{name} already exists here"));
    }
    let mut cmd = git(Path::new(dest)).ok_or("git not found")?;
    cmd.args(["clone", "--quiet", "--", url]).arg(&target);
    let (ok, _, err) = util::run_capture(cmd, None);
    if ok {
        Ok(target.to_string_lossy().into_owned())
    } else {
        let msg = err.trim();
        Err(msg
            .lines()
            .find(|l| l.starts_with("fatal:"))
            .unwrap_or(msg.lines().next().unwrap_or("Clone failed"))
            .trim_start_matches("fatal: ")
            .to_string())
    }
}

/// Git state for `dir`, as JSON for the pane:
/// `{root, branch, upstream, ahead, behind, changed, files: {name: letter}}`,
/// or `{}` outside a repository.
pub fn status_json(dir: &str) -> serde_json::Value {
    let empty = serde_json::json!({});
    let dir = Path::new(dir);
    let Some(root) = repo_root(dir) else {
        return empty;
    };
    let Some(mut cmd) = git(dir) else {
        return empty;
    };
    cmd.args([
        "status",
        "--porcelain=v1",
        "-z",
        "-b",
        "--ignored",
        "--",
        ".",
    ]);
    let (ok, out, _) = util::run_capture(cmd, None);
    if !ok {
        return empty;
    }
    let prefix = dir
        .strip_prefix(&root)
        .ok()
        .map(|p| p.to_string_lossy().into_owned())
        .filter(|p| !p.is_empty())
        .map(|p| format!("{p}/"))
        .unwrap_or_default();
    let s = parse_status(&out, &prefix);
    let remote = remote_name(&root).unwrap_or_default();
    let web = remote_web(&root, &remote).unwrap_or_default();
    let files: serde_json::Map<String, serde_json::Value> = s
        .files
        .into_iter()
        .map(|(k, v)| (k, serde_json::Value::String(v.to_string())))
        .collect();
    serde_json::json!({
        "root": root.to_string_lossy(),
        "branch": s.branch,
        "upstream": s.upstream,
        "ahead": s.ahead,
        "behind": s.behind,
        "changed": s.changed,
        "remote": remote,
        "web": web,
        "host": host_name(&web),
        "files": files,
    })
}

/// Runs `git fetch`, `git pull --ff-only` or `git push` in the repository
/// holding `dir`, or publishes a branch that has no upstream yet. Returns
/// git's own message on failure.
pub fn sync(dir: &str, action: &str) -> Result<String, String> {
    let root = repo_root(Path::new(dir)).ok_or("Not in a git repository")?;
    let remote;
    let args: Vec<&str> = match action {
        "fetch" => vec!["fetch", "--quiet"],
        "pull" => vec!["pull", "--ff-only", "--quiet"],
        "push" => vec!["push", "--quiet"],
        "publish" => {
            remote = remote_name(&root).ok_or("This repository has no remote")?;
            vec!["push", "--quiet", "--set-upstream", &remote, "HEAD"]
        }
        _ => return Err(format!("Unknown git action: {action}")),
    };
    let mut cmd = git(&root).ok_or("git not found")?;
    cmd.args(args);
    let (ok, out, err) = util::run_capture(cmd, None);
    if ok {
        Ok(out.trim().to_string())
    } else {
        let msg = err.trim();
        let line = msg
            .lines()
            .find(|l| l.starts_with("fatal:") || l.starts_with("error:") || l.starts_with("hint:"))
            .unwrap_or(msg.lines().next().unwrap_or("git failed"));
        Err(line
            .trim_start_matches("fatal: ")
            .trim_start_matches("error: ")
            .to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_branch_lines() {
        let s = parse_status("## main...origin/main [ahead 1, behind 2]\0", "");
        assert_eq!(
            (s.branch.as_str(), s.upstream, s.ahead, s.behind),
            ("main", true, 1, 2)
        );
        let s = parse_status("## No commits yet on dev\0", "");
        assert_eq!((s.branch.as_str(), s.upstream), ("dev", false));
        let s = parse_status("## HEAD (no branch)\0", "");
        assert_eq!(s.branch, "Detached");
    }

    #[test]
    fn turns_remotes_into_web_pages() {
        let gh = Some("https://github.com/m-uvex/loaf-fm".to_string());
        assert_eq!(web_url("git@github.com:m-uvex/loaf-fm.git"), gh);
        assert_eq!(web_url("https://github.com/m-uvex/loaf-fm.git\n"), gh);
        assert_eq!(web_url("ssh://git@github.com:22/m-uvex/loaf-fm"), gh);
        assert_eq!(web_url("https://user:tok@github.com/m-uvex/loaf-fm"), gh);
        assert_eq!(
            web_url("git@gitlab.com:group/sub/proj.git").as_deref(),
            Some("https://gitlab.com/group/sub/proj")
        );
        assert_eq!(web_url("/srv/repos/x.git"), None);
        assert_eq!(web_url("file:///srv/x"), None);
        assert_eq!(host_name("https://github.com/a/b"), "GitHub");
        assert_eq!(host_name("https://gitlab.gnome.org/a/b"), "GitLab");
        assert_eq!(host_name("https://git.example.com/a/b"), "");
    }

    #[test]
    fn clone_rejects_option_like_addresses() {
        assert!(clone("--upload-pack=x", "/tmp").is_err());
        assert!(clone("  ", "/tmp").is_err());
    }

    #[test]
    fn folds_paths_into_the_current_folder() {
        let out = "## main\0 M src/a.rs\0?? src/new/\0!! src/target/\0R  src/b.rs\0src/old.rs\0 M README.md\0UU src/deep/x.rs\0";
        let s = parse_status(out, "src/");
        assert_eq!(s.changed, 5);
        assert_eq!(s.files.get("a.rs"), Some(&'M'));
        assert_eq!(s.files.get("new"), Some(&'A'));
        assert_eq!(s.files.get("target"), Some(&'I'));
        assert_eq!(s.files.get("b.rs"), Some(&'M'));
        assert_eq!(s.files.get("deep"), Some(&'U'));
        assert!(!s.files.contains_key("README.md"));
        assert!(!s.files.contains_key("old.rs"));
    }

    #[test]
    fn reads_a_real_repository() {
        if util::which("git").is_none() {
            return;
        }
        let root = std::env::temp_dir().join(format!("loaf-git-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(root.join("sub")).unwrap();
        let run = |args: &[&str]| {
            let ok = Command::new("git")
                .arg("-C")
                .arg(&root)
                .args(args)
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .output()
                .unwrap()
                .status
                .success();
            assert!(ok, "git {args:?}");
        };
        run(&["init", "-q", "-b", "main"]);
        std::fs::write(root.join("sub/kept.txt"), "a").unwrap();
        std::fs::write(root.join(".gitignore"), "build/\n").unwrap();
        run(&["add", "."]);
        run(&[
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@t",
            "commit",
            "-qm",
            "init",
        ]);
        std::fs::write(root.join("sub/kept.txt"), "b").unwrap();
        std::fs::write(root.join("sub/fresh.txt"), "c").unwrap();
        std::fs::create_dir_all(root.join("sub/build")).unwrap();
        std::fs::write(root.join("sub/build/out"), "d").unwrap();
        let v = status_json(&root.join("sub").to_string_lossy());
        std::fs::remove_dir_all(&root).unwrap();
        assert_eq!(v["branch"], "main");
        assert_eq!(v["changed"], 2);
        assert_eq!(v["files"]["kept.txt"], "M");
        assert_eq!(v["files"]["fresh.txt"], "A");
        assert_eq!(v["files"]["build"], "I");
    }

    #[test]
    fn publishes_a_branch_without_upstream() {
        let base = std::env::temp_dir().join(format!("loaf-git-publish-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let (remote, work) = (base.join("remote.git"), base.join("work"));
        let run = |dir: &Path, args: &[&str]| {
            let mut cmd = git(dir).unwrap();
            cmd.args(args)
                .env("GIT_AUTHOR_NAME", "t")
                .env("GIT_AUTHOR_EMAIL", "t@t")
                .env("GIT_COMMITTER_NAME", "t")
                .env("GIT_COMMITTER_EMAIL", "t@t");
            assert!(util::run_capture(cmd, None).0, "git {args:?}");
        };
        std::fs::create_dir_all(&work).unwrap();
        run(&base, &["init", "--quiet", "--bare", "remote.git"]);
        run(&work, &["init", "--quiet", "-b", "main"]);
        run(
            &work,
            &["remote", "add", "origin", remote.to_str().unwrap()],
        );
        run(&work, &["commit", "--quiet", "--allow-empty", "-m", "one"]);
        let dir = work.to_str().unwrap();
        assert_eq!(status_json(dir)["upstream"], false);
        assert_eq!(status_json(dir)["remote"], "origin");
        sync(dir, "publish").unwrap();
        assert_eq!(status_json(dir)["upstream"], true);
        let _ = std::fs::remove_dir_all(&base);
    }
}
