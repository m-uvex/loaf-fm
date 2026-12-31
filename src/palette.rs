//! `.loaf` files: colour palettes and keybinding sets. A palette file is TOML
//! holding colours; a keybinding file holds action ids mapped to key sequences.
//! The file name is the entry's id, and a palette file with a built-in id
//! shadows the built-in one.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde::de::{Deserializer, Error as _};
use serde::{Deserialize, Serialize};

use crate::util;

/// Every colour role a palette mode holds.
pub const TOKENS: [&str; 21] = [
    "background",
    "surface_container_lowest",
    "surface_container_low",
    "surface_container",
    "surface_container_high",
    "surface_container_highest",
    "primary",
    "on_primary",
    "primary_container",
    "on_primary_container",
    "secondary_container",
    "on_secondary_container",
    "tertiary_container",
    "on_surface",
    "on_surface_variant",
    "outline",
    "outline_variant",
    "error",
    "on_error",
    "error_container",
    "on_error_container",
];

/// Ids of the generated entries Loaf lists beside the files.
const RESERVED: [&str; 2] = ["wallpaper", "custom"];
const MAX_BYTES: u64 = 64 * 1024;

/// In the order the pickers list them.
const BUILTINS: [(&str, &str); 9] = [
    ("lavender", include_str!("../assets/palettes/lavender.loaf")),
    ("amber", include_str!("../assets/palettes/amber.loaf")),
    (
        "catppuccin",
        include_str!("../assets/palettes/catppuccin.loaf"),
    ),
    ("nord", include_str!("../assets/palettes/nord.loaf")),
    (
        "tokyonight",
        include_str!("../assets/palettes/tokyonight.loaf"),
    ),
    ("gruvbox", include_str!("../assets/palettes/gruvbox.loaf")),
    ("rosepine", include_str!("../assets/palettes/rosepine.loaf")),
    (
        "everforest",
        include_str!("../assets/palettes/everforest.loaf"),
    ),
    ("breeze", include_str!("../assets/palettes/breeze.loaf")),
];

/// Used for a colour neither the file nor its base provides, in `TOKENS` order.
const DEFAULT_DARK: [&str; 21] = [
    "#121214", "#0d0e0f", "#18191a", "#1e2021", "#282a2b", "#333537", "#cfc6ab", "#201b0a",
    "#4c4732", "#ece2c6", "#454336", "#ece2c6", "#524332", "#e6e2dd", "#cac6c1", "#92908a",
    "#484742", "#e8a191", "#690005", "#4d211a", "#ffdad6",
];
const DEFAULT_LIGHT: [&str; 21] = [
    "#fcf8f4", "#ffffff", "#f7f2ed", "#f1ece6", "#ebe5df", "#e5dfd8", "#655e48", "#ffffff",
    "#ece2c6", "#201b0a", "#ece2cf", "#201b0a", "#f0ddd0", "#1d1c16", "#525048", "#7a7770",
    "#cbc7be", "#a33d2a", "#ffffff", "#f5ded6", "#410e0b",
];

pub type Colors = BTreeMap<String, String>;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Problem {
    pub file: String,
    /// 0 when the fault has no particular line.
    pub line: usize,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct Palette {
    pub id: String,
    pub name: String,
    pub author: String,
    pub description: String,
    pub base: String,
    pub builtin: bool,
    /// A user file standing in for a built-in of the same id.
    pub shadows: bool,
    /// The user's file, empty for a built-in.
    pub path: String,
    pub dark: Option<Colors>,
    pub light: Option<Colors>,
}

#[derive(Debug, Default, Serialize)]
pub struct Catalog {
    pub palettes: Vec<Palette>,
    pub errors: Vec<Problem>,
}

/// One keybinding file in the user's keybindings folder.
#[derive(Debug, Clone, Serialize)]
pub struct KeybindingFile {
    pub id: String,
    pub name: String,
    pub path: String,
    pub keys: BTreeMap<String, String>,
}

#[derive(Debug, Default, Serialize)]
pub struct KeybindingsCatalog {
    pub files: Vec<KeybindingFile>,
    pub errors: Vec<Problem>,
}

#[derive(Debug, Clone, Serialize)]
pub struct LoafKey {
    pub action: String,
    pub sequence: String,
}

/// What a `.loaf` file looks like before it is opened or edited.
#[derive(Debug, Clone, Serialize, Default)]
pub struct LoafView {
    pub ok: bool,
    /// "palette" | "keybindings"
    pub kind: String,
    pub name: String,
    pub author: String,
    pub description: String,
    pub base: String,
    pub dark: Option<Colors>,
    pub light: Option<Colors>,
    pub keys: Vec<LoafKey>,
    pub error: String,
}

struct Hex(String);

impl<'de> Deserialize<'de> for Hex {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = String::deserialize(deserializer)?;
        if is_hex(&value) {
            Ok(Hex(value))
        } else {
            Err(D::Error::custom(format!(
                "\"{value}\" is not a colour; use lowercase #rrggbb"
            )))
        }
    }
}

fn is_hex(value: &str) -> bool {
    value.len() == 7
        && value.starts_with('#')
        && value[1..]
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

#[derive(Deserialize)]
struct Header {
    loaf: i64,
    kind: String,
}

fn parse_header(text: &str) -> Result<Header, (usize, String)> {
    toml::from_str(text).map_err(|e| {
        let line = e.span().map_or(0, |span| line_of(text, span.start));
        (line, e.message().to_string())
    })
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FileShape {
    loaf: i64,
    kind: String,
    name: String,
    #[serde(default)]
    author: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    base: String,
    dark: Option<BTreeMap<toml::Spanned<String>, Hex>>,
    light: Option<BTreeMap<toml::Spanned<String>, Hex>>,
}

#[derive(Clone)]
struct Source {
    name: String,
    author: String,
    description: String,
    base: String,
    dark: Option<Colors>,
    light: Option<Colors>,
}

fn line_of(text: &str, offset: usize) -> usize {
    text.as_bytes()[..offset.min(text.len())]
        .iter()
        .filter(|b| **b == b'\n')
        .count()
        + 1
}

fn parse(text: &str) -> Result<Source, (usize, String)> {
    let header = parse_header(text)?;
    if header.loaf != 1 {
        return Err((
            0,
            format!("This palette needs a newer Loaf (format {}).", header.loaf),
        ));
    }
    if header.kind != "palette" {
        return Err((0, format!("\"{}\" is not a palette.", header.kind)));
    }
    let shape: FileShape = toml::from_str(text).map_err(|e| {
        let line = e.span().map_or(0, |span| line_of(text, span.start));
        (line, e.message().to_string())
    })?;
    if shape.loaf != 1 {
        return Err((
            0,
            format!("This palette needs a newer Loaf (format {}).", shape.loaf),
        ));
    }
    if shape.kind != "palette" {
        return Err((0, format!("\"{}\" is not a palette.", shape.kind)));
    }
    if shape.name.trim().is_empty() {
        return Err((0, "The name is empty.".to_string()));
    }
    let mode = |section: Option<BTreeMap<toml::Spanned<String>, Hex>>| {
        section
            .map(|table| {
                table
                    .into_iter()
                    .map(|(key, value)| {
                        let line = line_of(text, key.span().start);
                        let key = key.into_inner();
                        if TOKENS.contains(&key.as_str()) {
                            Ok((key, value.0))
                        } else {
                            Err((line, format!("\"{key}\" is not a colour Loaf knows.")))
                        }
                    })
                    .collect::<Result<Colors, _>>()
            })
            .transpose()
    };
    let dark = mode(shape.dark)?;
    let light = mode(shape.light)?;
    if dark.is_none() && light.is_none() {
        return Err((
            0,
            "A palette needs a [dark] or [light] section.".to_string(),
        ));
    }
    Ok(Source {
        name: shape.name,
        author: shape.author,
        description: shape.description,
        base: shape.base,
        dark,
        light,
    })
}

fn valid_stem(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && !id.starts_with('-')
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// Lowercase letters, digits and dashes, not starting with a dash.
pub fn valid_id(id: &str) -> bool {
    valid_stem(id) && !RESERVED.contains(&id)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct KeybindingsShape {
    loaf: i64,
    kind: String,
    name: String,
    #[serde(default)]
    keys: BTreeMap<String, String>,
}

#[derive(Clone)]
struct KeybindingsSource {
    name: String,
    keys: BTreeMap<String, String>,
}

fn parse_keybindings(text: &str) -> Result<KeybindingsSource, (usize, String)> {
    let header = parse_header(text)?;
    if header.loaf != 1 {
        return Err((
            0,
            format!(
                "This keybinding file needs a newer Loaf (format {}).",
                header.loaf
            ),
        ));
    }
    if header.kind != "keybindings" {
        return Err((0, format!("\"{}\" is not a keybinding file.", header.kind)));
    }
    let shape: KeybindingsShape = toml::from_str(text).map_err(|e| {
        let line = e.span().map_or(0, |span| line_of(text, span.start));
        (line, e.message().to_string())
    })?;
    if shape.loaf != 1 {
        return Err((
            0,
            format!(
                "This keybinding file needs a newer Loaf (format {}).",
                shape.loaf
            ),
        ));
    }
    if shape.kind != "keybindings" {
        return Err((0, format!("\"{}\" is not a keybinding file.", shape.kind)));
    }
    if shape.name.trim().is_empty() {
        return Err((0, "The name is empty.".to_string()));
    }
    let mut keys = BTreeMap::new();
    for (action, sequence) in shape.keys {
        let action = action.trim().to_string();
        let sequence = sequence.trim().to_string();
        if action.is_empty() {
            return Err((0, "A shortcut has no action id.".to_string()));
        }
        if sequence.is_empty() {
            return Err((0, format!("The shortcut for \"{action}\" is empty.")));
        }
        keys.insert(action, sequence);
    }
    Ok(KeybindingsSource {
        name: shape.name,
        keys,
    })
}

fn builtin_text(id: &str) -> Option<&'static str> {
    BUILTINS
        .iter()
        .find(|(name, _)| *name == id)
        .map(|(_, text)| *text)
}

/// A typed path, with a leading `~/` meaning the home folder.
pub fn expand_home(path: &str) -> PathBuf {
    match (path.strip_prefix("~/"), std::env::var_os("HOME")) {
        (Some(rest), Some(home)) => Path::new(&home).join(rest),
        _ => PathBuf::from(path),
    }
}

pub fn user_dir() -> PathBuf {
    util::data_home().join("loaf/palettes")
}

pub fn keybindings_dir() -> PathBuf {
    util::data_home().join("loaf/keybindings")
}

fn builtins_map() -> BTreeMap<String, Source> {
    BUILTINS
        .iter()
        .filter_map(|(id, text)| Some((id.to_string(), parse(text).ok()?)))
        .collect()
}

struct Loaded {
    source: Source,
    path: String,
}

/// One mode's colours with the base chain and the defaults filled in. A file
/// that names its own id as base builds on the built-in it shadows.
fn resolve(
    id: &str,
    dark: bool,
    loaded: &BTreeMap<String, Loaded>,
    builtins: &BTreeMap<String, Source>,
) -> Result<Colors, String> {
    let defaults = if dark { DEFAULT_DARK } else { DEFAULT_LIGHT };
    let mut colors = Colors::new();
    let mut seen: Vec<(String, bool)> = Vec::new();
    let mut next = Some((id.to_string(), false));
    while let Some((current, from_builtin)) = next.take() {
        let user = loaded.get(&current).filter(|_| !from_builtin);
        let (source, is_builtin) = match user {
            Some(found) => (&found.source, false),
            None => match builtins.get(&current) {
                Some(found) => (found, true),
                None => return Err(format!("The base palette \"{current}\" was not found.")),
            },
        };
        if seen.contains(&(current.clone(), is_builtin)) {
            return Err(format!("The base palettes of \"{id}\" form a loop."));
        }
        seen.push((current.clone(), is_builtin));
        let section = if dark { &source.dark } else { &source.light };
        for (key, value) in section.iter().flatten() {
            colors.entry(key.clone()).or_insert_with(|| value.clone());
        }
        if !source.base.is_empty() {
            next = Some((source.base.clone(), source.base == current));
        }
    }
    for (token, fallback) in TOKENS.iter().zip(defaults) {
        colors
            .entry(token.to_string())
            .or_insert_with(|| fallback.to_string());
    }
    Ok(colors)
}

fn read_limited(path: &Path) -> Result<String, String> {
    let meta = fs::metadata(path).map_err(|e| e.to_string())?;
    if !meta.is_file() {
        return Err("Not a file.".to_string());
    }
    if meta.len() > MAX_BYTES {
        return Err("The file is too large to be a palette.".to_string());
    }
    fs::read_to_string(path).map_err(|e| e.to_string())
}

/// Built-ins first in their fixed order, then the user's own by name. A file
/// that fails is listed under `errors` and leaves the built-in it would shadow.
pub fn load(dir: &Path) -> Catalog {
    let builtins = builtins_map();
    let mut catalog = Catalog::default();
    let mut loaded = BTreeMap::new();
    let mut files: Vec<PathBuf> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|e| e == "loaf"))
        .collect();
    files.sort();
    for path in files {
        let file = path.to_string_lossy().into_owned();
        let id = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        let mut fail = |line, message| {
            catalog.errors.push(Problem {
                file: file.clone(),
                line,
                message,
            })
        };
        if !valid_id(&id) {
            fail(
                0,
                "The file name may only use a-z, 0-9 and dashes.".to_string(),
            );
            continue;
        }
        match read_limited(&path)
            .map_err(|message| (0, message))
            .and_then(|text| parse(&text))
        {
            Ok(source) => {
                loaded.insert(id, Loaded { source, path: file });
            }
            Err((line, message)) => fail(line, message),
        }
    }

    // A file whose base is missing or loops is dropped, which can in turn
    // break the files built on it.
    loop {
        let broken = loaded.keys().find_map(|id| {
            resolve(id, true, &loaded, &builtins)
                .err()
                .map(|message| (id.clone(), message))
        });
        let Some((id, message)) = broken else { break };
        if let Some(entry) = loaded.remove(&id) {
            catalog.errors.push(Problem {
                file: entry.path,
                line: 0,
                message,
            });
        }
    }

    let mut ids: Vec<String> = BUILTINS.iter().map(|(id, _)| id.to_string()).collect();
    let mut own: Vec<&String> = loaded
        .keys()
        .filter(|id| builtin_text(id).is_none())
        .collect();
    own.sort_by_key(|id| loaded[*id].source.name.to_lowercase());
    ids.extend(own.into_iter().cloned());

    for id in ids {
        let user = loaded.get(&id);
        let Some(source) = user.map(|u| &u.source).or_else(|| builtins.get(&id)) else {
            continue;
        };
        let mode = |present: bool, dark: bool| {
            present
                .then(|| resolve(&id, dark, &loaded, &builtins).ok())
                .flatten()
        };
        catalog.palettes.push(Palette {
            name: source.name.clone(),
            author: source.author.clone(),
            description: source.description.clone(),
            base: source.base.clone(),
            builtin: builtin_text(&id).is_some(),
            shadows: user.is_some() && builtin_text(&id).is_some(),
            path: user.map(|u| u.path.clone()).unwrap_or_default(),
            dark: mode(source.dark.is_some(), true),
            light: mode(source.light.is_some(), false),
            id,
        });
    }
    catalog
}

pub fn catalog_json() -> String {
    serde_json::to_string(&load(&user_dir())).unwrap_or_else(|_| "{}".to_string())
}

/// What the editor hands over to be written.
#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Draft {
    pub name: String,
    pub author: String,
    pub description: String,
    pub base: String,
    pub dark: Option<Colors>,
    pub light: Option<Colors>,
}

fn quoted(value: &str) -> String {
    toml::Value::String(value.to_string()).to_string()
}

fn render(draft: &Draft) -> String {
    let mut out = String::from("loaf = 1\nkind = \"palette\"\n\n");
    out.push_str(&format!("name = {}\n", quoted(draft.name.trim())));
    for (key, value) in [
        ("author", &draft.author),
        ("description", &draft.description),
        ("base", &draft.base),
    ] {
        if !value.trim().is_empty() {
            out.push_str(&format!("{key} = {}\n", quoted(value.trim())));
        }
    }
    for (section, colors) in [("dark", &draft.dark), ("light", &draft.light)] {
        let Some(colors) = colors else { continue };
        out.push_str(&format!("\n[{section}]\n"));
        for token in TOKENS {
            if let Some(value) = colors.get(token) {
                out.push_str(&format!("{token} = {}\n", quoted(&value.to_lowercase())));
            }
        }
    }
    out
}

fn slug(name: &str) -> String {
    let mut slug = String::new();
    for c in name.to_lowercase().chars() {
        let c = match c {
            'é' | 'è' | 'ê' => 'e',
            'ç' => 'c',
            'ğ' => 'g',
            'ı' => 'i',
            'ö' | 'ó' => 'o',
            'ş' => 's',
            'ü' | 'ú' => 'u',
            other => other,
        };
        if c.is_ascii_alphanumeric() {
            slug.push(c);
        } else if !slug.is_empty() && !slug.ends_with('-') {
            slug.push('-');
        }
    }
    slug.trim_end_matches('-').chars().take(48).collect()
}

fn next_free_id(dir: &Path, stem: &str, fallback: &str, reserved: impl Fn(&str) -> bool) -> String {
    let base = if valid_stem(stem) && !RESERVED.contains(&stem) {
        stem.to_string()
    } else if valid_stem(fallback) {
        fallback.to_string()
    } else {
        "file".to_string()
    };
    let taken = |id: &str| reserved(id) || dir.join(format!("{id}.loaf")).exists();
    if !taken(&base) {
        return base;
    }
    (2..)
        .map(|n| format!("{base}-{n}"))
        .find(|id| !taken(id))
        .unwrap_or(base)
}

/// An id made from the name that no built-in or user file has yet.
fn free_id(dir: &Path, name: &str) -> String {
    let stem = slug(name);
    let stem = if valid_id(&stem) {
        stem
    } else {
        "palette".to_string()
    };
    let taken = |id: &str| builtin_text(id).is_some();
    if !taken(&stem) && !dir.join(format!("{stem}.loaf")).exists() {
        return stem;
    }
    (2..)
        .map(|n| format!("{stem}-{n}"))
        .find(|id| !taken(id) && !dir.join(format!("{id}.loaf")).exists())
        .unwrap_or(stem)
}

fn free_keybinding_id(dir: &Path, name: &str) -> String {
    let stem = slug(name);
    next_free_id(dir, &stem, "keybindings", |_| false)
}

fn write(dir: &Path, id: &str, text: &str) -> Result<String, String> {
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    util::write_atomic(&dir.join(format!("{id}.loaf")), text.as_bytes())
        .map_err(|e| e.to_string())?;
    Ok(id.to_string())
}

/// Writes the draft under `id`, or under a new id when `id` is empty.
/// Returns the id written.
pub fn save(dir: &Path, id: &str, draft: &Draft) -> Result<String, String> {
    let id = if id.is_empty() {
        free_id(dir, &draft.name)
    } else if valid_id(id) {
        id.to_string()
    } else {
        return Err("That palette id is not allowed.".to_string());
    };
    let text = render(draft);
    parse(&text).map_err(|(_, message)| message)?;
    write(dir, &id, &text)
}

/// Removes the user's file. For a shadowed built-in this restores it.
pub fn delete(dir: &Path, id: &str) -> Result<(), String> {
    if !valid_id(id) {
        return Err("That palette id is not allowed.".to_string());
    }
    fs::remove_file(dir.join(format!("{id}.loaf"))).map_err(|e| e.to_string())
}

/// Copies a checked file in under its own name, or a free one if that is taken.
pub fn import(dir: &Path, from: &Path) -> Result<String, String> {
    let text = read_limited(from)?;
    let source = parse(&text).map_err(|(line, message)| {
        if line > 0 {
            format!("Line {line}: {message}")
        } else {
            message
        }
    })?;
    let stem = from
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let id = if valid_id(&stem)
        && builtin_text(&stem).is_none()
        && !dir.join(format!("{stem}.loaf")).exists()
    {
        stem
    } else {
        free_id(dir, &source.name)
    };
    write(dir, &id, &text)
}

/// Writes the palette's file to `to`, which may be a folder. Never overwrites.
pub fn export(dir: &Path, id: &str, to: &Path) -> Result<String, String> {
    if !valid_id(id) {
        return Err("That palette id is not allowed.".to_string());
    }
    let own = dir.join(format!("{id}.loaf"));
    let text = if own.is_file() {
        read_limited(&own)?
    } else {
        builtin_text(id)
            .ok_or("That palette was not found.")?
            .to_string()
    };
    export_text(to, &format!("{id}.loaf"), &text)
}

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct KeybindingsDraft {
    pub name: String,
    pub keys: BTreeMap<String, String>,
}

fn render_keybindings(draft: &KeybindingsDraft) -> String {
    let mut out = String::from("loaf = 1\nkind = \"keybindings\"\n\n");
    out.push_str(&format!("name = {}\n", quoted(draft.name.trim())));
    out.push_str("\n[keys]\n");
    for (action, sequence) in &draft.keys {
        let action = action.trim();
        let sequence = sequence.trim();
        let key = if action
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
        {
            action.to_string()
        } else {
            quoted(action)
        };
        out.push_str(&format!("{key} = {}\n", quoted(sequence)));
    }
    out
}

/// Writes the draft as a keybinding file under `id`, or under a new id when
/// `id` is empty. Returns the id written.
pub fn keybindings_save(dir: &Path, id: &str, draft: &KeybindingsDraft) -> Result<String, String> {
    if draft.name.trim().is_empty() {
        return Err("The name is empty.".to_string());
    }
    for (action, sequence) in &draft.keys {
        if action.trim().is_empty() {
            return Err("A shortcut has no action id.".to_string());
        }
        if sequence.trim().is_empty() {
            return Err(format!("The shortcut for \"{}\" is empty.", action.trim()));
        }
    }
    let id = if id.is_empty() {
        free_keybinding_id(dir, &draft.name)
    } else if valid_stem(id) {
        id.to_string()
    } else {
        return Err("That keybinding id is not allowed.".to_string());
    };
    let text = render_keybindings(draft);
    parse_keybindings(&text).map_err(|(_, message)| message)?;
    write(dir, &id, &text)
}

pub fn keybindings_delete(dir: &Path, id: &str) -> Result<(), String> {
    if !valid_stem(id) {
        return Err("That keybinding id is not allowed.".to_string());
    }
    fs::remove_file(dir.join(format!("{id}.loaf"))).map_err(|e| e.to_string())
}

pub fn keybindings_import(dir: &Path, from: &Path) -> Result<String, String> {
    let text = read_limited(from)?;
    let source = parse_keybindings(&text).map_err(|(line, message)| {
        if line > 0 {
            format!("Line {line}: {message}")
        } else {
            message
        }
    })?;
    let stem = from
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let id = if valid_stem(&stem) && !dir.join(format!("{stem}.loaf")).exists() {
        stem
    } else {
        free_keybinding_id(dir, &source.name)
    };
    write(dir, &id, &text)
}

fn export_text(to: &Path, fallback_name: &str, text: &str) -> Result<String, String> {
    let target = if to.is_dir() {
        to.join(fallback_name)
    } else {
        to.to_path_buf()
    };
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&target)
        .map_err(|e| format!("{}: {e}", target.display()))?;
    std::io::Write::write_all(&mut file, text.as_bytes()).map_err(|e| e.to_string())?;
    Ok(target.to_string_lossy().into_owned())
}

/// Writes the keybinding file to `to`, which may be a folder. Never overwrites.
pub fn keybindings_export(dir: &Path, id: &str, to: &Path) -> Result<String, String> {
    if !valid_stem(id) {
        return Err("That keybinding id is not allowed.".to_string());
    }
    let own = dir.join(format!("{id}.loaf"));
    let text = read_limited(&own)?;
    export_text(to, &format!("{id}.loaf"), &text)
}

pub fn load_keybindings(dir: &Path) -> KeybindingsCatalog {
    let mut catalog = KeybindingsCatalog::default();
    let mut files: Vec<PathBuf> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|e| e == "loaf"))
        .collect();
    files.sort();
    for path in files {
        let file = path.to_string_lossy().into_owned();
        let id = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        let mut fail = |line, message| {
            catalog.errors.push(Problem {
                file: file.clone(),
                line,
                message,
            })
        };
        if !valid_stem(&id) {
            fail(
                0,
                "The file name may only use a-z, 0-9 and dashes.".to_string(),
            );
            continue;
        }
        match read_limited(&path)
            .map_err(|message| (0, message))
            .and_then(|text| parse_keybindings(&text))
        {
            Ok(source) => catalog.files.push(KeybindingFile {
                id,
                name: source.name,
                path: file,
                keys: source.keys,
            }),
            Err((line, message)) => fail(line, message),
        }
    }
    catalog
        .files
        .sort_by_key(|f| (f.name.to_lowercase(), f.id.clone()));
    catalog
}

pub fn keybindings_catalog_json() -> String {
    serde_json::to_string(&load_keybindings(&keybindings_dir()))
        .unwrap_or_else(|_| "{}".to_string())
}

fn line_message(line: usize, message: String) -> String {
    if line > 0 {
        format!("Line {line}: {message}")
    } else {
        message
    }
}

/// Reads any `.loaf` file for Quick Look or the file tab, resolving a palette
/// against its base chain and built-ins.
pub fn view_file(path: &Path) -> LoafView {
    let mut view = LoafView::default();
    let text = match read_limited(path) {
        Ok(text) => text,
        Err(message) => {
            view.error = message;
            return view;
        }
    };
    let header = match parse_header(&text) {
        Ok(header) => header,
        Err((line, message)) => {
            view.error = line_message(line, message);
            return view;
        }
    };
    match header.kind.as_str() {
        "palette" => {
            view.kind = "palette".to_string();
            let source = match parse(&text) {
                Ok(source) => source,
                Err((line, message)) => {
                    view.error = line_message(line, message);
                    return view;
                }
            };
            let builtins = builtins_map();
            let mut loaded = BTreeMap::new();
            if let Some(parent) = path.parent() {
                if let Ok(entries) = fs::read_dir(parent) {
                    for entry in entries.flatten() {
                        let p = entry.path();
                        if !p.extension().is_some_and(|e| e == "loaf") {
                            continue;
                        }
                        let Some(stem) = p
                            .file_stem()
                            .map(|s| s.to_string_lossy().into_owned())
                            .filter(|s| valid_stem(s))
                        else {
                            continue;
                        };
                        let Ok(other) = read_limited(&p) else {
                            continue;
                        };
                        let Ok(other_header) = parse_header(&other) else {
                            continue;
                        };
                        if other_header.kind != "palette" {
                            continue;
                        }
                        let Ok(other_source) = parse(&other) else {
                            continue;
                        };
                        loaded.insert(
                            stem,
                            Loaded {
                                source: other_source,
                                path: p.to_string_lossy().into_owned(),
                            },
                        );
                    }
                }
            }
            let stem = path
                .file_stem()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            let key = if valid_stem(&stem) {
                stem
            } else {
                "__loaf".to_string()
            };
            loaded.insert(
                key.clone(),
                Loaded {
                    source: source.clone(),
                    path: path.to_string_lossy().into_owned(),
                },
            );
            view.name = source.name.clone();
            view.author = source.author;
            view.description = source.description;
            view.base = source.base;
            if source.dark.is_some() {
                view.dark = resolve(&key, true, &loaded, &builtins).ok();
            }
            if source.light.is_some() {
                view.light = resolve(&key, false, &loaded, &builtins).ok();
            }
            view.ok = true;
        }
        "keybindings" => {
            view.kind = "keybindings".to_string();
            match parse_keybindings(&text) {
                Ok(source) => {
                    view.name = source.name;
                    view.keys = source
                        .keys
                        .into_iter()
                        .map(|(action, sequence)| LoafKey { action, sequence })
                        .collect();
                    view.ok = true;
                }
                Err((line, message)) => {
                    view.error = line_message(line, message);
                }
            }
        }
        other => {
            view.error = format!("\"{other}\" is not a Loaf file Loaf knows.");
        }
    }
    view
}

/// Writes the draft over `path`, keeping the path the user opened.
pub fn save_to_path(path: &Path, draft: &Draft) -> Result<String, String> {
    let text = render(draft);
    parse(&text).map_err(|(_, message)| message)?;
    util::write_atomic(path, text.as_bytes()).map_err(|e| e.to_string())?;
    Ok(path.to_string_lossy().into_owned())
}

mod generate;
pub use generate::{generate_json, Seed};

#[cfg(test)]
mod tests;
