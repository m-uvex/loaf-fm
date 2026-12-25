//! Office files for the viewer tab and Quick Look: Word, Excel, PowerPoint,
//! their OpenDocument counterparts and RTF, read without any office suite.
//! Documents become rich text, sheets a grid of shown values, slides a list
//! of placed items. The old binary formats go through LibreOffice when it is
//! installed.

mod docx;
mod html;
mod motion;
mod odf;
mod pptx;
mod rtf;
mod sheet;
mod xml;

use serde::Serialize;
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::zip::Zip;

#[derive(Serialize, Default, Debug)]
pub struct Office {
    pub ok: bool,
    pub error: String,
    /// "document" | "sheet" | "slides"
    pub kind: String,
    /// Part of the file was left out because it is very large.
    pub truncated: bool,
    /// Document: page width and side margin in pixels, and the pages' rich text.
    pub page_width: f64,
    pub margin: f64,
    pub pages: Vec<String>,
    pub sheets: Vec<sheet::Sheet>,
    pub slide_width: f64,
    pub slide_height: f64,
    pub slides: Vec<pptx::Slide>,
}

/// Formats Loaf reads itself.
fn native_ext(ext: &str) -> bool {
    matches!(
        ext,
        "docx"
            | "docm"
            | "dotx"
            | "odt"
            | "ott"
            | "rtf"
            | "xlsx"
            | "xlsm"
            | "xltx"
            | "ods"
            | "ots"
            | "pptx"
            | "pptm"
            | "ppsx"
            | "potx"
            | "odp"
            | "otp"
    )
}

/// The format LibreOffice turns an old binary file into.
fn modern_ext(ext: &str) -> Option<&'static str> {
    match ext {
        "doc" | "dot" => Some("docx"),
        "xls" | "xlt" => Some("xlsx"),
        "ppt" | "pps" | "pot" => Some("pptx"),
        _ => None,
    }
}

fn libreoffice() -> Option<&'static str> {
    static FOUND: std::sync::OnceLock<Option<&'static str>> = std::sync::OnceLock::new();
    *FOUND.get_or_init(|| {
        ["soffice", "libreoffice"].into_iter().find(|c| {
            std::env::var_os("PATH")
                .is_some_and(|p| std::env::split_paths(&p).any(|d| d.join(c).is_file()))
        })
    })
}

/// Whether Loaf can show this file. Old formats count only with LibreOffice
/// around, so they keep opening in their own app otherwise.
pub fn supported(path: &Path) -> bool {
    let ext = ext_of(path);
    native_ext(&ext) || (modern_ext(&ext).is_some() && libreoffice().is_some())
}

fn ext_of(path: &Path) -> String {
    path.extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn key_for(path: &Path) -> String {
    use std::hash::{Hash, Hasher};
    use std::os::unix::fs::MetadataExt;
    let mut h = std::collections::hash_map::DefaultHasher::new();
    path.hash(&mut h);
    if let Ok(m) = fs::metadata(path) {
        (m.mtime(), m.mtime_nsec(), m.len()).hash(&mut h);
    }
    format!("{:016x}", h.finish())
}

/// The file as JSON, or "" while it is still being read in the background;
/// ask again shortly. The last few files stay in memory.
pub fn open_json(path: &Path) -> String {
    static READ: Mutex<Vec<(String, Option<String>)>> = Mutex::new(Vec::new());
    const KEEP: usize = 3;
    let key = key_for(path);
    let mut read = READ.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((_, json)) = read.iter().find(|(k, _)| *k == key) {
        return json.clone().unwrap_or_default();
    }
    read.push((key.clone(), None));
    drop(read);
    let path = path.to_path_buf();
    std::thread::spawn(move || {
        // A malformed file must end in an error, not in endless loading.
        let doc = std::panic::catch_unwind(|| open(&path)).unwrap_or_else(|_| Office {
            error: "This file is damaged.".into(),
            ..Default::default()
        });
        let json = serde_json::to_string(&doc).unwrap_or_else(|_| "{}".into());
        let mut read = READ.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(slot) = read.iter_mut().find(|(k, _)| *k == key) {
            slot.1 = Some(json);
        }
        while read.iter().filter(|(_, j)| j.is_some()).count() > KEEP {
            if let Some(i) = read.iter().position(|(_, j)| j.is_some()) {
                read.remove(i);
            }
        }
    });
    String::new()
}

pub fn open(path: &Path) -> Office {
    match read(path) {
        Ok(mut o) => {
            o.ok = true;
            o
        }
        Err(error) => Office {
            error,
            ..Default::default()
        },
    }
}

fn read(path: &Path) -> Result<Office, String> {
    let dir = crate::util::cache_home()
        .join("loaf")
        .join("office")
        .join(key_for(path));
    let ext = ext_of(path);
    if let Some(modern) = modern_ext(&ext) {
        let converted = convert(path, modern, &dir)?;
        return read_modern(&converted, &dir);
    }
    read_modern(path, &dir)
}

fn read_modern(path: &Path, dir: &Path) -> Result<Office, String> {
    if ext_of(path) == "rtf" {
        let data = fs::read(path).map_err(|e| e.to_string())?;
        return rtf::read(&data);
    }
    if fs::metadata(path).is_ok_and(|m| m.len() == 0) {
        return Err("This file is empty.".into());
    }
    let zip = Zip::open(path)
        .map_err(|e| e.to_string())?
        // Password-protected files aren't ZIP files any more.
        .ok_or("This file is damaged or protected with a password.")?;
    let pack = Package { zip, dir };
    // By what is inside, so a wrong extension still opens.
    if pack.zip.has("word/document.xml") {
        docx::read(&pack)
    } else if pack.zip.has("xl/workbook.xml") {
        sheet::read_xlsx(&pack)
    } else if pack.zip.has("ppt/presentation.xml") {
        pptx::read(&pack)
    } else if pack.zip.has("content.xml") {
        odf::read(&pack)
    } else {
        Err("This doesn't look like an office file.".into())
    }
}

fn convert(path: &Path, to: &str, dir: &Path) -> Result<PathBuf, String> {
    let app = libreoffice().ok_or("Install LibreOffice to view this older format.")?;
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let out = dir.join(format!("{stem}.{to}"));
    if out.exists() {
        return Ok(out);
    }
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    // Its own profile, so this works while LibreOffice is open.
    let profile = format!(
        "-env:UserInstallation=file://{}",
        crate::trash::encode_path(&dir.join("profile"))
    );
    let mut cmd = std::process::Command::new(app);
    cmd.args([&profile, "--headless", "--convert-to", to, "--outdir"])
        .arg(dir)
        .arg(path);
    crate::util::run_capture(cmd, None);
    let _ = fs::remove_dir_all(dir.join("profile"));
    out.exists()
        .then_some(out)
        .ok_or_else(|| "LibreOffice couldn't read this file.".into())
}

/// An opened file and the cache folder its pictures go to.
pub(crate) struct Package<'a> {
    pub zip: Zip,
    pub dir: &'a Path,
}

pub(crate) struct Rel {
    /// Part name inside the file, or the address when `external`.
    pub target: String,
    pub external: bool,
    pub kind: String,
}

impl Package<'_> {
    pub fn xml(&self, part: &str) -> Option<xml::Node> {
        xml::parse(&self.zip.read(part)?)
    }

    /// Relationships of a part: id to target.
    pub fn rels(&self, part: &str) -> HashMap<String, Rel> {
        let (dir, name) = part.rsplit_once('/').unwrap_or(("", part));
        let Some(x) = self.xml(&format!("{dir}/_rels/{name}.rels")) else {
            return HashMap::new();
        };
        x.all("Relationship")
            .filter_map(|r| {
                let external = r.attr("TargetMode") == Some("External");
                let target = r.attr("Target")?;
                Some((
                    r.attr("Id")?.to_string(),
                    Rel {
                        target: if external {
                            target.to_string()
                        } else {
                            join_part(dir, target)
                        },
                        external,
                        kind: r
                            .attr("Type")
                            .and_then(|t| t.rsplit('/').next())
                            .unwrap_or("")
                            .to_string(),
                    },
                ))
            })
            .collect()
    }

    /// Unpacks a picture and returns its file:// address; None for formats
    /// that can't be shown (Windows metafiles).
    pub fn picture(&self, part: &str) -> Option<String> {
        let ext = part.rsplit('.').next()?.to_ascii_lowercase();
        if !matches!(
            ext.as_str(),
            "png" | "jpg" | "jpeg" | "gif" | "bmp" | "webp" | "svg"
        ) {
            return None;
        }
        let name: String = part
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '.' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        let out = self.dir.join(name);
        if !out.exists() {
            let bytes = self.zip.read(part)?;
            fs::create_dir_all(self.dir).ok()?;
            fs::write(&out, bytes).ok()?;
        }
        Some(format!("file://{}", crate::trash::encode_path(&out)))
    }
}

/// `target` as seen from the folder `dir` of a package.
fn join_part(dir: &str, target: &str) -> String {
    let mut parts: Vec<&str> = if target.starts_with('/') {
        Vec::new()
    } else {
        dir.split('/').filter(|p| !p.is_empty()).collect()
    };
    for p in target.split('/') {
        match p {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            p => parts.push(p),
        }
    }
    parts.join("/")
}

#[cfg(test)]
mod tests;
