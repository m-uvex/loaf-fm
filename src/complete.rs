//! Completions for the path bar while a path is being typed.

use crate::util;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{channel, Sender};
use std::sync::OnceLock;

const MAX_ITEMS: usize = 100;

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Item {
    pub name: String,
    /// The whole path bar text once this is picked, folders ending in "/".
    pub text: String,
    pub is_dir: bool,
}

#[derive(Debug, Default, Serialize)]
pub struct Completions {
    pub items: Vec<Item>,
    /// What can be filled in after the cursor without changing what was
    /// typed: the part every name with exactly this start has in common.
    pub inline: String,
    /// The same for Tab, which may also correct the letter case.
    pub common: String,
}

/// Runs a lookup on the one completion thread. Only the newest waiting job
/// runs, so a folder on a dead network drive holds up completions and nothing
/// else, however much is typed meanwhile.
pub fn submit(job: Box<dyn FnOnce() + Send>) {
    static QUEUE: OnceLock<Sender<Box<dyn FnOnce() + Send>>> = OnceLock::new();
    let queue = QUEUE.get_or_init(|| {
        let (tx, rx) = channel::<Box<dyn FnOnce() + Send>>();
        std::thread::spawn(move || {
            while let Ok(mut job) = rx.recv() {
                while let Ok(newer) = rx.try_recv() {
                    job = newer;
                }
                job();
            }
        });
        tx
    });
    let _ = queue.send(job);
}

/// The folder that typed text ending in "/" refers to.
fn folder_for(typed_dir: &str, base: &Path) -> Option<PathBuf> {
    if let Some(rest) = typed_dir.strip_prefix("~/") {
        return Some(util::home().join(rest));
    }
    if let Some(rest) = typed_dir.strip_prefix("file://") {
        return Some(crate::trash::decode_path(rest));
    }
    if typed_dir.contains("://") {
        return None;
    }
    Some(base.join(typed_dir))
}

fn common_start<'a>(texts: impl Iterator<Item = &'a str>) -> String {
    let mut out: Option<Vec<char>> = None;
    for text in texts {
        out = Some(match out {
            None => text.chars().collect(),
            Some(prev) => prev
                .into_iter()
                .zip(text.chars())
                .take_while(|(a, b)| a.to_lowercase().eq(b.to_lowercase()))
                .map(|(a, _)| a)
                .collect(),
        });
    }
    out.unwrap_or_default().into_iter().collect()
}

/// What `text` could become. Relative text is looked up in `base`.
pub fn complete(text: &str, base: &Path, show_hidden: bool) -> Completions {
    if text == "~" {
        return Completions {
            common: "~/".into(),
            ..Default::default()
        };
    }
    let split = text.rfind('/').map_or(0, |i| i + 1);
    let (typed_dir, prefix) = text.split_at(split);
    if text.is_empty() {
        return Completions::default();
    }
    let Some(rd) = folder_for(typed_dir, base).and_then(|d| std::fs::read_dir(d).ok()) else {
        return Completions::default();
    };
    let lower = prefix.to_lowercase();
    let mut names: Vec<(String, bool)> = rd
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().into_string().ok()?;
            let hidden = name.starts_with('.') && !show_hidden && !prefix.starts_with('.');
            if hidden || !name.to_lowercase().starts_with(&lower) {
                return None;
            }
            // Only links need the extra look at what they point to.
            let is_dir = match e.file_type() {
                Ok(t) if t.is_symlink() => e.path().is_dir(),
                Ok(t) => t.is_dir(),
                Err(_) => false,
            };
            Some((name, is_dir))
        })
        .collect();
    names.sort_by(|a, b| {
        b.1.cmp(&a.1)
            .then_with(|| crate::listing::natural_cmp(&a.0, &b.0))
    });
    let all: Vec<Item> = names
        .into_iter()
        .map(|(name, is_dir)| Item {
            text: format!("{typed_dir}{name}{}", if is_dir { "/" } else { "" }),
            name,
            is_dir,
        })
        .collect();
    // With nothing typed after the slash there is no name to finish yet.
    let (inline, common) = if prefix.is_empty() {
        (String::new(), String::new())
    } else {
        let texts = || all.iter().map(|i| i.text.as_str());
        (
            common_start(texts().filter(|t| t.starts_with(text))),
            common_start(texts()),
        )
    };
    let mut items = all;
    items.truncate(MAX_ITEMS);
    Completions {
        items,
        inline,
        common,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn completes_names_as_typed() {
        let d = std::env::temp_dir().join(format!("loaf-typed-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        for dir in ["Documents/Work", "Downloads", "Music", ".hidden"] {
            std::fs::create_dir_all(d.join(dir)).unwrap();
        }
        std::fs::write(d.join("Mfile"), b"").unwrap();
        let at = |text: &str| complete(text, &d, false);
        let names =
            |text: &str| -> Vec<String> { at(text).items.into_iter().map(|i| i.name).collect() };

        let c = at("Do");
        assert_eq!(c.inline, "Do");
        assert_eq!(names("do"), ["Documents", "Downloads"]);
        assert_eq!(at("Doc").inline, "Documents/");
        assert_eq!(at("doc").inline, "", "typed text keeps its case");
        assert_eq!(at("doc").common, "Documents/", "Tab corrects it");
        assert_eq!(names("M"), ["Music", "Mfile"], "folders before files");
        assert_eq!(at("Mf").inline, "Mfile");
        assert_eq!(names("Documents/"), ["Work"]);
        assert_eq!(at("Documents/").inline, "");
        assert_eq!(at("Documents/W").inline, "Documents/Work/");
        assert_eq!(names("."), [".hidden"]);
        assert!(!names("./").contains(&".hidden".to_string()));

        let base = d.to_string_lossy();
        assert_eq!(
            at(&format!("{base}/Mus")).inline,
            format!("{base}/Music/"),
            "absolute paths"
        );
        assert!(at("smb://server/").items.is_empty());
        assert!(at("nothing").items.is_empty());
        assert_eq!(at("~").common, "~/");
        std::fs::remove_dir_all(&d).unwrap();
    }
}
