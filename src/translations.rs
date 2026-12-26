//! Catalogues published on the website between releases, so a new or updated
//! language reaches installed copies without an app update. cpp/native.cpp
//! loads them on top of the embedded ones, which still supply anything a
//! download lacks.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, SystemTime};

use serde_json::Value;

use crate::selfupdate::{parse_checksums, sha256_of};
use crate::util;

/// Filled by .github/workflows/translations.yml.
const BASE_URL: &str = "https://loaf.muvex.dev/i18n";
const MANIFEST: &str = "manifest.json";
const SUMS: &str = "SHA256SUMS";

static RUNNING: AtomicBool = AtomicBool::new(false);

/// Must match downloadedTranslationsDir() in cpp/native.cpp.
pub fn dir() -> PathBuf {
    util::data_home().join("loaf").join("translations")
}

/// Fetches new catalogues on a worker thread unless the last attempt is
/// younger than `max_age`. Failures are silent: the embedded catalogues keep
/// working.
pub fn refresh_in_background(max_age: Duration) {
    let dir = dir();
    let marker = dir.join(".checked");
    let age = fs::metadata(&marker)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| SystemTime::now().duration_since(t).ok());
    if age.is_some_and(|age| age < max_age) || RUNNING.swap(true, Ordering::SeqCst) {
        return;
    }
    // Written before the fetch so a failing network is not retried at once.
    let _ = fs::create_dir_all(&dir);
    let _ = fs::write(&marker, b"");
    std::thread::spawn(move || {
        if let Err(error) = refresh(BASE_URL, &dir) {
            if std::env::var_os("LOAF_VERBOSE").is_some() {
                eprintln!("loaf: translations not refreshed: {error}");
            }
        }
        RUNNING.store(false, Ordering::SeqCst);
    });
}

/// A catalogue name from the manifest becomes a file name, so anything that
/// could leave the folder is refused.
fn is_catalogue_name(name: &str) -> bool {
    name.strip_prefix("loaf_")
        .and_then(|rest| rest.strip_suffix(".qm"))
        .is_some_and(|code| {
            !code.is_empty()
                && code
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '@'))
        })
}

fn parse_manifest(text: &str) -> Result<Vec<String>, String> {
    let value: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
    let files = value["files"]
        .as_array()
        .ok_or("manifest has no file list")?;
    Ok(files
        .iter()
        .filter_map(Value::as_str)
        .filter(|name| is_catalogue_name(name))
        .map(str::to_string)
        .collect())
}

fn curl() -> Command {
    let mut command = Command::new("curl");
    command.args(["-fsSL", "--max-time", "60", "-A", "loaf-translations"]);
    command
}

/// Downloads `name` into a temp file and returns it only if the checksum holds.
fn download(base: &str, dir: &Path, name: &str, expected: &str) -> Result<PathBuf, String> {
    let tmp = dir.join(format!(".{name}.{}", std::process::id()));
    let ok = curl()
        .arg("-o")
        .arg(&tmp)
        .arg(format!("{base}/{name}"))
        .status()
        .map_err(|e| e.to_string())?
        .success();
    if ok && sha256_of(&tmp).is_ok_and(|got| got == expected) {
        return Ok(tmp);
    }
    let _ = fs::remove_file(&tmp);
    Err(format!("{name} failed to download or verify"))
}

/// Brings `dir` in line with the published set and returns how many catalogues
/// changed. A file that fails to verify leaves the old copy in place.
fn refresh(base: &str, dir: &Path) -> Result<usize, String> {
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let sums_out = curl()
        .arg(format!("{base}/{SUMS}"))
        .output()
        .map_err(|e| e.to_string())?;
    if !sums_out.status.success() {
        return Err("no published translations".to_string());
    }
    let sums = parse_checksums(&String::from_utf8_lossy(&sums_out.stdout));
    let expected = sums.get(MANIFEST).ok_or("manifest is not checksummed")?;
    let tmp = download(base, dir, MANIFEST, expected)?;
    let text = fs::read_to_string(&tmp).map_err(|e| e.to_string());
    let _ = fs::remove_file(&tmp);
    let names = parse_manifest(&text?)?;

    let mut changed = 0;
    let mut failure = None;
    for name in &names {
        let Some(expected) = sums.get(name) else {
            continue;
        };
        let target = dir.join(name);
        if sha256_of(&target).is_ok_and(|have| &have == expected) {
            continue;
        }
        match download(base, dir, name, expected)
            .and_then(|tmp| fs::rename(tmp, &target).map_err(|e| e.to_string()))
        {
            Ok(()) => changed += 1,
            Err(error) => failure = Some(error),
        }
    }
    // Languages withdrawn from the site should leave the picker too.
    for entry in fs::read_dir(dir).map_err(|e| e.to_string())?.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if is_catalogue_name(&name) && !names.contains(&name) {
            let _ = fs::remove_file(entry.path());
            changed += 1;
        }
    }
    match failure {
        Some(error) => Err(error),
        None => Ok(changed),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_only_plain_catalogue_names() {
        for good in ["loaf_et.qm", "loaf_pt_BR.qm", "loaf_sr@latin.qm"] {
            assert!(is_catalogue_name(good), "{good}");
        }
        for bad in [
            "loaf_.qm",
            "loaf_../x.qm",
            "loaf_a/b.qm",
            "../loaf_et.qm",
            "loaf_et.ts",
            "manifest.json",
        ] {
            assert!(!is_catalogue_name(bad), "{bad}");
        }
    }

    #[test]
    fn installs_verified_catalogues_and_drops_withdrawn_ones() {
        let root = std::env::temp_dir().join(format!("loaf-i18n-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let (remote, local) = (root.join("remote"), root.join("local"));
        fs::create_dir_all(&remote).unwrap();
        fs::create_dir_all(&local).unwrap();
        fs::write(remote.join("loaf_et.qm"), b"estonian").unwrap();
        fs::write(remote.join("loaf_lt.qm"), b"tampered").unwrap();
        fs::write(
            remote.join(MANIFEST),
            r#"{"files":["loaf_et.qm","loaf_lt.qm"]}"#,
        )
        .unwrap();
        fs::write(local.join("loaf_lt.qm"), b"old lithuanian").unwrap();
        fs::write(local.join("loaf_xx.qm"), b"withdrawn").unwrap();
        let sums = format!(
            "{}  {MANIFEST}\n{}  loaf_et.qm\n{}  loaf_lt.qm\n",
            sha256_of(&remote.join(MANIFEST)).unwrap(),
            sha256_of(&remote.join("loaf_et.qm")).unwrap(),
            "0".repeat(64),
        );
        fs::write(remote.join(SUMS), sums).unwrap();

        let base = format!("file://{}", remote.display());
        assert!(refresh(&base, &local).is_err());
        assert_eq!(fs::read(local.join("loaf_et.qm")).unwrap(), b"estonian");
        assert_eq!(
            fs::read(local.join("loaf_lt.qm")).unwrap(),
            b"old lithuanian"
        );
        assert!(!local.join("loaf_xx.qm").exists());
        assert_eq!(fs::read_dir(&local).unwrap().count(), 2);

        let _ = fs::remove_dir_all(&root);
    }
}
