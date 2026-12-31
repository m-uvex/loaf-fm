//! `LoafEngine`: one file view (a pane / tab). It is a QAbstractListModel
//! the grid and list views bind to directly, so QML never parses JSON per
//! item and only visible delegates are created.
//!
//! All disk access (listing, searching, archive listing) happens on worker
//! threads; results come back through `qt_thread().queue(..)`. A generation
//! counter drops results from scans that were superseded. An inotify watcher
//! keeps the shown folder up to date with minimal row updates.

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!(<QtCore/QAbstractListModel>);
        type QAbstractListModel;

        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
        include!("cxx-qt-lib/qmodelindex.h");
        type QModelIndex = cxx_qt_lib::QModelIndex;
        include!("cxx-qt-lib/qhash.h");
        type QHash_i32_QByteArray = cxx_qt_lib::QHash<cxx_qt_lib::QHashPair_i32_QByteArray>;
        include!("cxx-qt-lib/qlist.h");
        type QList_i32 = cxx_qt_lib::QList<i32>;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[base = QAbstractListModel]
        #[qproperty(QString, current_path)]
        #[qproperty(QString, current_dir_name)]
        #[qproperty(QString, location_kind)]
        #[qproperty(QString, breadcrumbs_json)]
        #[qproperty(bool, can_go_back)]
        #[qproperty(bool, can_go_forward)]
        #[qproperty(bool, show_hidden)]
        #[qproperty(bool, show_backup)]
        #[qproperty(QString, group_by)]
        #[qproperty(bool, group_ascending)]
        #[qproperty(QString, sort_by)]
        #[qproperty(bool, sort_ascending)]
        #[qproperty(QString, folder_position)]
        #[qproperty(QString, view_mode)]
        #[qproperty(QString, filter_text)]
        #[qproperty(i32, item_count)]
        #[qproperty(bool, loading)]
        #[qproperty(QString, error_text)]
        #[qproperty(bool, is_searching_everywhere)]
        #[qproperty(QString, search_query)]
        #[qproperty(bool, searching)]
        #[qproperty(bool, search_shallow)]
        #[qproperty(bool, read_only)]
        #[qproperty(bool, dir_only)]
        #[qproperty(QString, portal_filter_json)]
        #[qproperty(i32, meta_revision)]
        #[qproperty(QString, directory_size_text)]
        #[qproperty(QString, directory_size_state)]
        #[qproperty(QString, selection_size_text)]
        #[qproperty(QString, selection_size_state)]
        type LoafEngine = super::PaneRust;
    }
    unsafe extern "RustQt" {
        #[inherit]
        #[cxx_name = "beginResetModel"]
        fn begin_reset_model(self: Pin<&mut LoafEngine>);
        #[inherit]
        #[cxx_name = "endResetModel"]
        fn end_reset_model(self: Pin<&mut LoafEngine>);
        #[inherit]
        #[cxx_name = "beginInsertRows"]
        fn begin_insert_rows(
            self: Pin<&mut LoafEngine>,
            parent: &QModelIndex,
            first: i32,
            last: i32,
        );
        #[inherit]
        #[cxx_name = "endInsertRows"]
        fn end_insert_rows(self: Pin<&mut LoafEngine>);
        #[inherit]
        #[cxx_name = "beginRemoveRows"]
        fn begin_remove_rows(
            self: Pin<&mut LoafEngine>,
            parent: &QModelIndex,
            first: i32,
            last: i32,
        );
        #[inherit]
        #[cxx_name = "endRemoveRows"]
        fn end_remove_rows(self: Pin<&mut LoafEngine>);
        #[inherit]
        fn index(self: &LoafEngine, row: i32, column: i32, parent: &QModelIndex) -> QModelIndex;

        #[inherit]
        #[qsignal]
        #[cxx_name = "dataChanged"]
        fn data_changed(
            self: Pin<&mut LoafEngine>,
            top_left: &QModelIndex,
            bottom_right: &QModelIndex,
            roles: &QList_i32,
        );

        #[qinvokable]
        #[cxx_override]
        fn data(self: &LoafEngine, index: &QModelIndex, role: i32) -> QVariant;
        #[qinvokable]
        #[cxx_override]
        #[cxx_name = "roleNames"]
        fn role_names(self: &LoafEngine) -> QHash_i32_QByteArray;
        #[qinvokable]
        #[cxx_override]
        #[cxx_name = "rowCount"]
        fn row_count(self: &LoafEngine, parent: &QModelIndex) -> i32;
    }

    unsafe extern "RustQt" {
        /// A scan finished and the rows are up to date.
        #[qsignal]
        fn loaded(self: Pin<&mut LoafEngine>);
        /// Bookshelf metadata refresh finished; QML should reload shelf data.
        #[qsignal]
        fn bookshelf_changed(self: Pin<&mut LoafEngine>);
    }

    unsafe extern "RustQt" {
        #[qinvokable]
        fn set_path(self: Pin<&mut LoafEngine>, path: &QString) -> bool;
        #[qinvokable]
        fn navigate_up(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn go_back(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn go_forward(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn refresh(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn refresh_with_reset(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn open_trash(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn open_recent(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn open_starred(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn search(self: Pin<&mut LoafEngine>, query: &QString, scope: &QString, contents: bool);
        /// Same as `search` with extra criteria as JSON (size/date/type/case/regex).
        #[qinvokable]
        fn search_advanced(
            self: Pin<&mut LoafEngine>,
            query: &QString,
            scope: &QString,
            contents: bool,
            criteria_json: &QString,
        );
        #[qinvokable]
        fn clear_search(self: Pin<&mut LoafEngine>);
        /// The running search as JSON (`text`, `everywhere`, `criteria`), for
        /// the search box to show; empty when not searching.
        #[qinvokable]
        fn search_spec(self: &LoafEngine) -> QString;
        /// The absolute path of the file `text` names, or "" if it is not one.
        #[qinvokable]
        fn typed_file(self: &LoafEngine, text: &QString) -> QString;
        #[qinvokable]
        fn set_filter(self: Pin<&mut LoafEngine>, text: &QString);
        /// Picker rules for the portal file chooser: the selected filter as
        /// JSON ("", or {"name", "patterns": [["glob"|"mime", pattern], ..]})
        /// and whether only directories may be picked. Empty JSON clears.
        #[qinvokable]
        fn set_picker_rules(self: Pin<&mut LoafEngine>, filter_json: &QString, dir_only: bool);
        #[qinvokable]
        fn toggle_show_hidden(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn set_selected_size_paths(self: Pin<&mut LoafEngine>, paths_json: &QString);
        #[qinvokable]
        fn set_selection_paths(self: Pin<&mut LoafEngine>, paths_json: &QString);
        #[qinvokable]
        fn toggle_show_backup(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn set_group(self: Pin<&mut LoafEngine>, group_by: &QString, ascending: bool);
        #[qinvokable]
        fn toggle_group_order(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn set_sort(self: Pin<&mut LoafEngine>, key: &QString, ascending: bool);
        #[qinvokable]
        fn toggle_sort_order(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn change_folder_position(self: Pin<&mut LoafEngine>, position: &QString);
        #[qinvokable]
        fn set_view(self: Pin<&mut LoafEngine>, mode: &QString);
        #[qinvokable]
        fn toggle_view_mode(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn apply_view_prefs(self: Pin<&mut LoafEngine>, prefs_json: &QString);
        #[qinvokable]
        fn reload_starred(self: Pin<&mut LoafEngine>);
        #[qinvokable]
        fn set_extra_columns(self: Pin<&mut LoafEngine>, keys_json: &QString);
        #[qinvokable]
        fn entry_meta(self: &LoafEngine, path: &QString, key: &QString) -> QString;
        #[qinvokable]
        fn all_columns_json(self: &LoafEngine) -> QString;

        /// JSON {location, back, forward} for tabs and session restore.
        #[qinvokable]
        fn get_state(self: &LoafEngine) -> QString;
        #[qinvokable]
        fn restore_state(self: Pin<&mut LoafEngine>, state: &QString);

        #[qinvokable]
        fn path_at(self: &LoafEngine, row: i32) -> QString;
        #[qinvokable]
        fn item_json(self: &LoafEngine, row: i32) -> QString;
        /// rows: JSON array of row numbers -> JSON array of paths.
        #[qinvokable]
        fn paths_for_rows(self: &LoafEngine, rows: &QString) -> QString;
        #[qinvokable]
        fn row_of(self: &LoafEngine, path: &QString) -> i32;
        /// Rows whose names match a shell-style pattern ("*.jpg").
        #[qinvokable]
        fn rows_matching(self: &LoafEngine, pattern: &QString) -> QString;
        /// Keeps only paths that are still shown (JSON array in and out).
        #[qinvokable]
        fn filter_existing(self: &LoafEngine, paths_json: &QString) -> QString;
        /// Paths of rows first..=last (for shift-selection ranges).
        #[qinvokable]
        fn paths_in_range(self: &LoafEngine, first: i32, last: i32) -> QString;
        /// JSON array of group headers and their start indices: [{"title": "Today", "start": 0, "count": 5}, ...]
        #[qinvokable]
        fn groups_json(self: &LoafEngine) -> QString;
        #[qinvokable]
        fn date_groups_json(self: &LoafEngine) -> QString;
        /// JSON array of item objects for rows start..start+count
        #[qinvokable]
        fn items_json_slice(self: &LoafEngine, start: i32, count: i32) -> QString;
        /// Bookshelf shelf/disc data for the current directory.
        #[qinvokable]
        fn bookshelf_json(self: &LoafEngine) -> QString;
        /// Refresh SGDB metadata in background; emits bookshelf_changed when done.
        #[qinvokable]
        fn refresh_bookshelf_metadata(self: Pin<&mut LoafEngine>);
        /// Whether the bookshelf view can be used in the current folder.
        #[qinvokable]
        fn offers_bookshelf(self: &LoafEngine) -> bool;
        /// Whether the current folder is the user's own games folder.
        #[qinvokable]
        fn is_home_games(self: &LoafEngine) -> bool;
        /// Game title, cover and launchable executables for the current dir.
        #[qinvokable]
        fn game_info_json(self: &LoafEngine) -> QString;
    }

    impl cxx_qt::Threading for LoafEngine {}
    impl cxx_qt::Initialize for LoafEngine {}
}

use crate::listing::{self, Change, Entry, SortSpec};
use crate::message::{Message, MessageKey};
use crate::{archive, state, trash, util, watcher, xdg};
use core::pin::Pin;
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::{
    QByteArray, QHash, QHashPair_i32_QByteArray, QList, QModelIndex, QString, QVariant,
};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;

#[derive(Clone, Debug, PartialEq)]
enum Loc {
    Dir(PathBuf),
    Trash,
    Recent,
    Starred,
    Search {
        root: PathBuf,
        /// Searching the whole home folder, not one the user was in.
        everywhere: bool,
        query: String,
        contents: bool,
        /// JSON criteria string so refreshes keep the advanced filters.
        criteria: String,
    },
    /// Browsing inside an archive file (read-only).
    Archive {
        file: PathBuf,
        inner: String,
    },
    Mtp(crate::mtp::Location),
}

pub const ARCHIVE_SCHEME: &str = "archive://";

/// Splits "archive://<file>#<member>" (without the scheme). Folder and file
/// names may contain `#`, so the split is at the first `#` whose left side
/// is an existing file.
pub fn split_archive_url(rest: &str) -> (PathBuf, String) {
    for (i, _) in rest.match_indices('#') {
        let file = Path::new(&rest[..i]);
        if file.is_file() {
            return (file.to_path_buf(), rest[i + 1..].to_string());
        }
    }
    if Path::new(rest).is_file() {
        return (PathBuf::from(rest), String::new());
    }
    let (file, inner) = rest.split_once('#').unwrap_or((rest, ""));
    (PathBuf::from(file), inner.to_string())
}

impl std::fmt::Display for Loc {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Loc::Dir(p) => write!(f, "{}", p.to_string_lossy()),
            Loc::Mtp(location) => write!(f, "{}", location.url()),
            Loc::Trash => write!(f, "trash:///"),
            Loc::Recent => write!(f, "recent:///"),
            Loc::Starred => write!(f, "starred:///"),
            Loc::Search { root, .. } => write!(f, "{}", root.to_string_lossy()),
            Loc::Archive { file, inner } => {
                write!(f, "{}{}#{}", ARCHIVE_SCHEME, file.to_string_lossy(), inner)
            }
        }
    }
}

/// Marks a history entry that is a search (see `history_key`).
const SEARCH_KEY: &str = "search:";

fn parse_search_key(key: &str) -> Option<(Loc, Loc)> {
    let v: serde_json::Value = serde_json::from_str(key.strip_prefix(SEARCH_KEY)?).ok()?;
    let text = |k: &str| v.get(k).and_then(|x| x.as_str());
    let flag = |k: &str| v.get(k).and_then(|x| x.as_bool()).unwrap_or(false);
    let from = Loc::parse(text("from")?)?;
    let search = Loc::Search {
        root: PathBuf::from(text("root")?),
        everywhere: flag("everywhere"),
        query: text("query")?.to_string(),
        contents: flag("contents"),
        criteria: text("criteria").unwrap_or_default().to_string(),
    };
    Some((search, from))
}

/// The trail after moving to `target`: kept while `target` is the trail or
/// one of its ancestors, otherwise `target` starts a new one. `from` stands
/// in for a pane that has no trail yet.
fn next_trail(trail: Option<&Path>, from: Option<&Path>, target: &Path) -> PathBuf {
    trail
        .or(from)
        .filter(|t| t.starts_with(target))
        .unwrap_or(target)
        .to_path_buf()
}

fn parse_criteria(json: &str) -> crate::search::Criteria {
    serde_json::from_str(json).unwrap_or_default()
}

impl Loc {
    fn parse(s: &str) -> Option<Loc> {
        let s = s.trim();
        if s.starts_with("mtp:") {
            return crate::mtp::Location::parse(s).map(Loc::Mtp);
        }
        match s {
            "trash:///" | "trash:" | "trash://" => return Some(Loc::Trash),
            "recent:///" | "recent:" => return Some(Loc::Recent),
            "starred:///" | "starred:" => return Some(Loc::Starred),
            _ => {}
        }
        if let Some(rest) = s.strip_prefix(ARCHIVE_SCHEME) {
            let (file, inner) = split_archive_url(rest);
            return Some(Loc::Archive {
                file,
                inner: inner.trim_matches('/').to_string(),
            });
        }
        let path = if let Some(rest) = s.strip_prefix("file://") {
            trash::decode_path(rest)
        } else if s == "~" {
            util::home()
        } else if let Some(rest) = s.strip_prefix("~/") {
            util::home().join(rest)
        } else {
            PathBuf::from(s)
        };
        if !path.is_absolute() {
            return None;
        }
        if path.is_dir() {
            return Some(Loc::Dir(path));
        }
        if path.is_file() && archive::is_archive(&path) {
            return Some(Loc::Archive {
                file: path,
                inner: String::new(),
            });
        }
        None
    }

    fn kind(&self) -> &'static str {
        match self {
            Loc::Dir(_) => "dir",
            Loc::Mtp(_) => "mtp",
            Loc::Trash => "trash",
            Loc::Recent => "recent",
            Loc::Starred => "starred",
            Loc::Search { .. } => "search",
            Loc::Archive { .. } => "archive",
        }
    }
}

/// An archive, its size and time, and what is in it.
type ArchiveCache = (PathBuf, (u64, i64, i64), Vec<archive::Entry>);

pub struct PaneRust {
    current_path: QString,
    current_dir_name: QString,
    location_kind: QString,
    breadcrumbs_json: QString,
    can_go_back: bool,
    can_go_forward: bool,
    show_hidden: bool,
    show_backup: bool,
    group_by: QString,
    group_ascending: bool,
    sort_by: QString,
    sort_ascending: bool,
    folder_position: QString,
    view_mode: QString,
    filter_text: QString,
    item_count: i32,
    loading: bool,
    error_text: QString,
    is_searching_everywhere: bool,
    search_query: QString,
    searching: bool,
    /// The search did not look into subfolders (see `search::is_shallow`).
    search_shallow: bool,
    /// The user picked a sort order for these results, so they are no longer
    /// listed best match first.
    results_sorted: bool,
    read_only: bool,
    dir_only: bool,
    portal_filter_json: QString,
    portal_filter: Option<crate::portal::filters::Filter>,
    meta_revision: i32,
    extra_columns: Vec<String>,
    meta_cache: std::collections::HashMap<String, std::collections::HashMap<String, String>>,
    meta_generation: Arc<AtomicU64>,

    loc: Loc,
    /// Location to return to when a search is cleared.
    before_search: Option<Loc>,
    /// Deepest folder of the current path bar chain: going up keeps it, so
    /// the folders below stay reachable as faded crumbs.
    trail: Option<PathBuf>,
    /// Shared entries: filtering never re-copies rows, it just makes a new
    /// list of `Arc`s pointing at the same entries.
    all: Vec<Arc<Entry>>,
    rows: Vec<Arc<Entry>>,
    selected_paths: HashSet<String>,
    starred: HashSet<String>,
    back: Vec<String>,
    forward: Vec<String>,
    generation: Arc<AtomicU64>,
    /// A watcher refresh is already queued; further bursts coalesce into it.
    refresh_queued: Arc<AtomicBool>,
    watcher: Option<watcher::DirWatcher>,
    archive_cache: Option<ArchiveCache>,
    pub date_ctx: listing::DateGroupContext,
    directory_size_text: QString,
    directory_size_state: QString,
    selection_size_text: QString,
    selection_size_state: QString,
    dir_size_lane: crate::size_totals::SizeLane,
    sel_size_lane: crate::size_totals::SizeLane,
    last_dir_size_key: Option<Vec<String>>,
}

impl Default for PaneRust {
    fn default() -> Self {
        let home = util::home();
        Self {
            current_path: QString::from(&*home.to_string_lossy()),
            current_dir_name: QString::from("Home"),
            location_kind: QString::from("dir"),
            breadcrumbs_json: QString::from("[]"),
            can_go_back: false,
            can_go_forward: false,
            show_hidden: state::get_bool("show_hidden", false),
            show_backup: state::get_bool("show_backup", false),
            group_by: QString::from(&*state::get_or("group_by", "none")),
            group_ascending: state::get_bool("group_ascending", true),
            sort_by: QString::from(&*state::get_or("sort_by", "name")),
            sort_ascending: state::get_bool("sort_ascending", true),
            folder_position: QString::from(&*state::get_or("folder_position", "first")),
            view_mode: QString::from(&*state::get_or("view_mode", "grid")),
            filter_text: QString::default(),
            item_count: 0,
            loading: false,
            error_text: QString::default(),
            is_searching_everywhere: false,
            search_query: QString::default(),
            searching: false,
            search_shallow: false,
            results_sorted: false,
            read_only: false,
            dir_only: false,
            portal_filter_json: QString::default(),
            portal_filter: None,
            meta_revision: 0,
            extra_columns: Vec::new(),
            meta_cache: std::collections::HashMap::new(),
            meta_generation: Arc::new(AtomicU64::new(0)),
            loc: Loc::Dir(home),
            before_search: None,
            trail: None,
            all: Vec::new(),
            rows: Vec::new(),
            selected_paths: HashSet::new(),
            starred: xdg::starred()
                .into_iter()
                .map(|p| p.to_string_lossy().to_string())
                .collect(),
            back: Vec::new(),
            forward: Vec::new(),
            generation: Arc::new(AtomicU64::new(0)),
            refresh_queued: Arc::new(AtomicBool::new(false)),
            watcher: None,
            archive_cache: None,
            date_ctx: listing::DateGroupContext::default(),
            directory_size_text: QString::default(),
            directory_size_state: QString::default(),
            selection_size_text: QString::default(),
            selection_size_state: QString::default(),
            dir_size_lane: crate::size_totals::SizeLane::default(),
            sel_size_lane: crate::size_totals::SizeLane::default(),
            last_dir_size_key: None,
        }
    }
}

// Model roles (Qt::UserRole + n).
const ROLE_BASE: i32 = 0x0100;
const ROLE_SELECTED: i32 = ROLE_BASE + 21;
const ROLES: [&str; 22] = [
    "name",
    "path",
    "is_dir",
    "is_symlink",
    "is_hidden",
    "size",
    "size_str",
    "modified",
    "icon",
    "system_icon",
    "category",
    "thumbable",
    "thumb_id",
    "detail",
    "display_name",
    "starred",
    "parent_path",
    "date_group",
    "group_label",
    "custom_icon",
    "type_icon",
    "selected",
];

pub fn hex_path(p: &str) -> String {
    use std::fmt::Write;
    let mut s = String::with_capacity(p.len() * 2);
    for b in p.as_bytes() {
        let _ = write!(s, "{:02x}", b);
    }
    s
}

/// Icon details of one file, as the file list would show it.
pub fn file_icon_json(path: &std::path::Path) -> String {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    match listing::entry_for(path, &name, &Default::default()) {
        Some(e) => {
            let ctx = listing::DateGroupContext::default();
            entry_json(&e, false, &ctx, "none").to_string()
        }
        None => "{}".into(),
    }
}

/// Icon override key of an entry. The scan already looked inside ".ts" files.
fn type_key(e: &Entry) -> &'static str {
    if e.category == "video" {
        return "video";
    }
    listing::icon_type_key(&e.name, e.is_dir)
}

fn entry_json(
    e: &Entry,
    starred: bool,
    date_ctx: &listing::DateGroupContext,
    group_by: &str,
) -> serde_json::Value {
    let date_group = listing::date_group_label(e.modified, date_ctx);
    let group_label = listing::group_label(e, group_by, date_ctx);
    let per_icon = crate::custom_icons::spec(&e.path).unwrap_or_default();
    let type_key = type_key(e);
    let type_setting = crate::custom_icons::type_icon(type_key)
        .or_else(|| crate::custom_icons::type_icon(e.category));
    let type_spec = type_setting
        .as_deref()
        .filter(|s| s.starts_with('{'))
        .unwrap_or_default()
        .to_string();
    let thumb_wanted = match type_setting.as_deref() {
        Some("thumbnail") => e.thumbable,
        Some(s) if s.starts_with('{') => false,
        _ => e.thumbable,
    };
    let show_thumb = per_icon.is_empty() && thumb_wanted;
    serde_json::json!({
        "name": e.name,
        "path": e.path,
        "is_dir": e.is_dir,
        "is_symlink": e.is_symlink,
        "is_hidden": e.is_hidden,
        "size": e.size,
        "size_str": if e.is_dir { "-".to_string() } else { util::format_size(e.size) },
        "modified": e.modified,
        "icon": e.icon,
        "system_icon": e.system_icon,
        "category": e.category,
        "thumbable": show_thumb,
        "thumb_id": if show_thumb { format!("{}-{}", hex_path(&e.path), e.modified) } else { String::new() },
        "detail": e.detail,
        "parent_path": e.detail,
        "display_name": e.display_name,
        "starred": starred,
        "date_group": date_group,
        "group_label": group_label,
        "custom_icon": per_icon,
        "type_icon": type_spec,
    })
}

#[derive(serde::Serialize)]
struct Crumb {
    name: String,
    path: String,
    icon: String,
    system_icon: String,
    is_root_place: bool,
    is_forward: bool,
}

fn crumb(name: &str, path: &str, icon: &str, sys: &str, root: bool) -> Crumb {
    Crumb {
        name: name.into(),
        path: path.into(),
        icon: icon.into(),
        system_icon: sys.into(),
        is_root_place: root,
        is_forward: false,
    }
}

/// Breadcrumbs for a real folder: start at Home for anything inside ~$USER,
/// or at the filesystem root for system paths.
/// A phone (NectarLink, KDE Connect) or cloud account (rclone) mounted
/// somewhere: its mount root and name.
fn phone_mount_for_path(path: &Path) -> Option<(PathBuf, String)> {
    crate::nectarlink::mount_for_path(path)
        .or_else(|| crate::kdeconnect::mount_for_path(path))
        .or_else(|| crate::rclone::cloud_mount_for_path(path))
}

fn dir_crumbs(target: &Path) -> Vec<Crumb> {
    let home = util::home();
    let mut out = Vec::new();

    if let Some((mount_root, label)) = phone_mount_for_path(target) {
        let cloud = crate::rclone::cloud_mount_for_path(&mount_root).is_some();
        out.push(crumb(
            &label,
            &mount_root.to_string_lossy(),
            if cloud { "cloud" } else { "device-mobile" },
            if cloud {
                "folder-cloud"
            } else {
                "phone-symbolic"
            },
            true,
        ));
        let mut cur = mount_root.clone();
        if let Ok(rel) = target.strip_prefix(&mount_root) {
            for comp in rel.components() {
                if let std::path::Component::Normal(c) = comp {
                    cur.push(c);
                    out.push(crumb(
                        &c.to_string_lossy(),
                        &cur.to_string_lossy(),
                        "folder",
                        "folder",
                        false,
                    ));
                }
            }
        }
    } else if target.starts_with(&home) {
        out.push(crumb(
            "Home",
            &home.to_string_lossy(),
            "house",
            "user-home-symbolic",
            true,
        ));
        let mut cur = home.clone();
        if let Ok(rel) = target.strip_prefix(&home) {
            for comp in rel.components() {
                if let std::path::Component::Normal(c) = comp {
                    cur.push(c);
                    let name = c.to_string_lossy().to_string();
                    // Match XDG places for nicer icons (Pictures, Downloads, Documents, etc.)
                    let (icon, sys) = match name.as_str() {
                        "Documents" => ("file-text", "folder-documents-symbolic"),
                        "Downloads" => ("download", "folder-download-symbolic"),
                        "Pictures" => ("image", "folder-pictures-symbolic"),
                        "Music" => ("music", "folder-music-symbolic"),
                        "Videos" => ("video", "folder-videos-symbolic"),
                        "Desktop" => ("desktop", "user-desktop-symbolic"),
                        _ => ("folder", "folder"),
                    };
                    out.push(crumb(&name, &cur.to_string_lossy(), icon, sys, false));
                }
            }
        }
    } else if let Some((mount_root, label)) = crate::network::gvfs_mount_for_path(target) {
        out.push(crumb(
            &label,
            &mount_root.to_string_lossy(),
            "globe",
            "folder-remote",
            true,
        ));
        let mut cur = mount_root.clone();
        if let Ok(rel) = target.strip_prefix(&mount_root) {
            for comp in rel.components() {
                if let std::path::Component::Normal(c) = comp {
                    cur.push(c);
                    out.push(crumb(
                        &c.to_string_lossy(),
                        &cur.to_string_lossy(),
                        "folder",
                        "folder",
                        false,
                    ));
                }
            }
        }
    } else {
        out.push(crumb(
            "root",
            "/",
            "hard-drive",
            "drive-harddisk-symbolic",
            true,
        ));
        let mut cur = PathBuf::from("/");
        if let Ok(rel) = target.strip_prefix("/") {
            for comp in rel.components() {
                if let std::path::Component::Normal(c) = comp {
                    cur.push(c);
                    out.push(crumb(
                        &c.to_string_lossy(),
                        &cur.to_string_lossy(),
                        "folder",
                        "folder",
                        false,
                    ));
                }
            }
        }
    }

    out
}

fn portal_filter_matches_entry(
    entry: &Entry,
    portal_filter: Option<&crate::portal::filters::Filter>,
    mime_matches: &impl Fn(&str, &crate::portal::filters::Filter) -> bool,
) -> bool {
    entry.is_dir || portal_filter.is_none_or(|filter| filter.matches(&entry.name, mime_matches))
}

fn changed_selection_ranges(
    rows: &[Arc<Entry>],
    old_selected: &HashSet<String>,
    new_selected: &HashSet<String>,
) -> Vec<(i32, i32)> {
    let mut ranges = Vec::new();
    let mut start: Option<i32> = None;
    for (idx, entry) in rows.iter().enumerate() {
        let was = old_selected.contains(&entry.path);
        let now = new_selected.contains(&entry.path);
        if was != now {
            if start.is_none() {
                start = Some(idx as i32);
            }
        } else if let Some(first) = start.take() {
            ranges.push((first, (idx - 1) as i32));
        }
    }
    if let Some(first) = start {
        ranges.push((first, (rows.len() - 1) as i32));
    }
    ranges
}

impl qobject::LoafEngine {
    pub fn row_count(&self, _parent: &QModelIndex) -> i32 {
        self.rows.len() as i32
    }

    pub fn role_names(&self) -> QHash<QHashPair_i32_QByteArray> {
        let mut h = QHash::<QHashPair_i32_QByteArray>::default();
        for (i, name) in ROLES.iter().enumerate() {
            h.insert(ROLE_BASE + i as i32, QByteArray::from(*name));
        }
        h
    }

    pub fn data(&self, index: &QModelIndex, role: i32) -> QVariant {
        let row = index.row();
        let Some(e) = (row >= 0).then(|| self.rows.get(row as usize)).flatten() else {
            return QVariant::default();
        };
        let s = |v: &str| QVariant::from(&QString::from(v));
        // Integer dispatch (indices follow ROLES): no string compares per read.
        match role - ROLE_BASE {
            0 => s(&e.name),
            1 => s(&e.path),
            2 => QVariant::from(&e.is_dir),
            3 => QVariant::from(&e.is_symlink),
            4 => QVariant::from(&e.is_hidden),
            5 => QVariant::from(&(e.size as i64)),
            6 => {
                if e.is_dir {
                    s("-")
                } else {
                    s(&util::format_size(e.size))
                }
            }
            7 => QVariant::from(&e.modified),
            8 => s(e.icon),
            9 => s(e.system_icon),
            10 => s(e.category),
            11 => {
                let per = crate::custom_icons::spec(&e.path);
                let type_key = type_key(e);
                let type_setting = crate::custom_icons::type_icon(type_key)
                    .or_else(|| crate::custom_icons::type_icon(e.category));
                let thumb_wanted = match type_setting.as_deref() {
                    Some("thumbnail") => e.thumbable,
                    Some(v) if v.starts_with('{') => false,
                    _ => e.thumbable,
                };
                QVariant::from(
                    &((per.is_none() && thumb_wanted)
                        || crate::custom_icons::get(&e.path).is_some()),
                )
            }
            12 => {
                // A custom icon is shown through the thumbnail path. Its file
                // name changes with every change, so no mtime is needed.
                if let Some(icon) = crate::custom_icons::get(&e.path) {
                    s(&format!("{}-0", hex_path(&icon)))
                } else {
                    let per = crate::custom_icons::spec(&e.path);
                    let type_key = type_key(e);
                    let type_setting = crate::custom_icons::type_icon(type_key)
                        .or_else(|| crate::custom_icons::type_icon(e.category));
                    let thumb_wanted = match type_setting.as_deref() {
                        Some("thumbnail") => e.thumbable,
                        Some(v) if v.starts_with('{') => false,
                        _ => e.thumbable,
                    };
                    if per.is_none() && thumb_wanted {
                        use std::fmt::Write;
                        let mut id = hex_path(&e.path);
                        let _ = write!(id, "-{}", e.modified);
                        s(&id)
                    } else {
                        s("")
                    }
                }
            }
            13 | 16 => s(&e.detail),
            14 => s(&e.display_name),
            15 => QVariant::from(&self.starred.contains(&e.path)),
            17 => s(&listing::date_group_label(e.modified, &self.date_ctx)),
            18 => {
                let gb = self.group_by().to_string();
                if gb == "none" {
                    s("")
                } else {
                    s(&listing::group_label(e, &gb, &self.date_ctx))
                }
            }
            19 => s(&crate::custom_icons::spec(&e.path).unwrap_or_default()),
            20 => {
                let t = crate::custom_icons::type_icon(e.category).unwrap_or_default();
                if t.starts_with('{') {
                    s(&t)
                } else {
                    s("")
                }
            }
            21 => QVariant::from(&self.selected_paths.contains(&e.path)),
            _ => QVariant::default(),
        }
    }

    fn apply_rows(mut self: Pin<&mut Self>, new_rows: Vec<Arc<Entry>>, reset: bool) {
        // A full reset is cheaper for the view than thousands of row ops.
        let big_change = !reset && {
            let old = &self.rows;
            old.len().abs_diff(new_rows.len()) > 2000
        };
        if reset || big_change {
            self.as_mut().begin_reset_model();
            self.as_mut().rust_mut().rows = new_rows;
            self.as_mut().end_reset_model();
        } else {
            let changes = listing::diff(&self.rows, &new_rows);
            let root = QModelIndex::default();
            for c in changes {
                match c {
                    Change::Remove { at, count } => {
                        self.as_mut()
                            .begin_remove_rows(&root, at as i32, (at + count - 1) as i32);
                        self.as_mut().rust_mut().rows.drain(at..at + count);
                        self.as_mut().end_remove_rows();
                    }
                    Change::Insert { at, items } => {
                        let n = items.len();
                        self.as_mut()
                            .begin_insert_rows(&root, at as i32, (at + n - 1) as i32);
                        let rows = &mut self.as_mut().rust_mut().rows;
                        rows.splice(at..at, items);
                        self.as_mut().end_insert_rows();
                    }
                    Change::Update { at, item } => {
                        self.as_mut().rust_mut().rows[at] = item;
                        let idx = self.index(at as i32, 0, &root);
                        self.as_mut()
                            .data_changed(&idx, &idx, &QList::<i32>::default());
                    }
                }
            }
        }
        let n = self.rows.len() as i32;
        if *self.item_count() != n {
            self.as_mut().set_item_count(n);
        }
        self.update_directory_size_total();
    }

    fn is_local_size_loc(&self) -> bool {
        matches!(
            self.loc,
            Loc::Dir(_) | Loc::Search { .. } | Loc::Trash | Loc::Recent | Loc::Starred
        )
    }

    fn update_directory_size_total(mut self: Pin<&mut Self>) {
        // Totalling a phone or cloud folder walks the whole device over the
        // network and slows everything else on that mount down with it.
        let device_mount = matches!(&self.loc, Loc::Dir(p) if phone_mount_for_path(p).is_some());
        if !self.is_local_size_loc() || !self.error_text().is_empty() || device_mount {
            self.dir_size_lane.cancel();
            self.as_mut().rust_mut().last_dir_size_key = None;
            self.as_mut().set_directory_size_text(QString::default());
            self.as_mut()
                .set_directory_size_state(QString::from("unavailable"));
            return;
        }
        if *self.loading() && self.rows.is_empty() {
            return;
        }
        let mut key: Vec<String> = self.rows.iter().map(|e| e.path.clone()).collect();
        key.sort();
        if self.last_dir_size_key.as_ref() == Some(&key) && !self.directory_size_state().is_empty()
        {
            return;
        }
        self.as_mut().rust_mut().last_dir_size_key = Some(key);
        let dir_root = match &self.loc {
            Loc::Dir(p) => Some(p.clone()),
            _ => None,
        };
        if self.rows.is_empty() && dir_root.is_none() {
            self.dir_size_lane.cancel();
            self.as_mut()
                .set_directory_size_text(QString::from(&*util::format_size(0)));
            self.as_mut()
                .set_directory_size_state(QString::from("ready"));
            return;
        }
        let paths: Vec<PathBuf> = self.rows.iter().map(|e| PathBuf::from(&e.path)).collect();
        self.as_mut().set_directory_size_text(QString::default());
        self.as_mut()
            .set_directory_size_state(QString::from("calculating"));
        let thread = self.qt_thread();
        self.dir_size_lane
            .request(paths, dir_root, move |gen, gen_ref, out| {
                let _ = thread.queue(move |mut pane| {
                    if gen_ref.load(Ordering::SeqCst) != gen {
                        return;
                    }
                    pane.as_mut()
                        .set_directory_size_text(QString::from(&*out.text));
                    pane.as_mut()
                        .set_directory_size_state(QString::from(out.state));
                });
            });
    }

    pub fn set_selection_paths(mut self: Pin<&mut Self>, paths_json: &QString) {
        let parsed: HashSet<String> = serde_json::from_str::<Vec<String>>(&paths_json.to_string())
            .unwrap_or_default()
            .into_iter()
            .collect();
        if self.selected_paths == parsed {
            return;
        }
        let ranges = changed_selection_ranges(&self.rows, &self.selected_paths, &parsed);
        self.as_mut().rust_mut().selected_paths = parsed;
        if ranges.is_empty() {
            return;
        }
        let root = QModelIndex::default();
        let mut roles = QList::<i32>::default();
        roles.append(ROLE_SELECTED);
        for (first, last) in ranges {
            let top = self.index(first, 0, &root);
            let bottom = self.index(last, 0, &root);
            self.as_mut().data_changed(&top, &bottom, &roles);
        }
    }

    pub fn set_selected_size_paths(mut self: Pin<&mut Self>, paths_json: &QString) {
        let parsed: Vec<String> =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if parsed.is_empty() {
            self.sel_size_lane.cancel();
            self.as_mut().set_selection_size_text(QString::default());
            self.as_mut().set_selection_size_state(QString::default());
            return;
        }
        if !self.is_local_size_loc() {
            self.sel_size_lane.cancel();
            self.as_mut().set_selection_size_text(QString::default());
            self.as_mut()
                .set_selection_size_state(QString::from("unavailable"));
            return;
        }
        let paths: Vec<PathBuf> = parsed.into_iter().map(PathBuf::from).collect();
        self.as_mut().set_selection_size_text(QString::default());
        self.as_mut()
            .set_selection_size_state(QString::from("calculating"));
        let thread = self.qt_thread();
        self.sel_size_lane
            .request(paths, None, move |gen, gen_ref, out| {
                let _ = thread.queue(move |mut pane| {
                    if gen_ref.load(Ordering::SeqCst) != gen {
                        return;
                    }
                    pane.as_mut()
                        .set_selection_size_text(QString::from(&*out.text));
                    pane.as_mut()
                        .set_selection_size_state(QString::from(out.state));
                });
            });
    }

    fn sort_spec(&self) -> SortSpec {
        SortSpec {
            group_by: self.group_by().to_string(),
            group_ascending: *self.group_ascending(),
            key: self.sort_by().to_string(),
            ascending: *self.sort_ascending(),
            folders: self.folder_position().to_string(),
        }
    }

    fn visible_rows(&self) -> Vec<Arc<Entry>> {
        // Lowercased once here; `visible` compares against name_lower.
        let filter = listing::lower_filter(&self.filter_text().to_string());
        let show_hidden = *self.show_hidden();
        let show_backup = *self.show_backup();
        // Trash, recent and search lists show everything they found.
        let honour_hidden = matches!(self.loc, Loc::Dir(_) | Loc::Archive { .. } | Loc::Mtp(_));
        let dir_only = *self.dir_only();
        let mime_patterns = self
            .portal_filter
            .as_ref()
            .map(|filter| {
                filter
                    .patterns
                    .iter()
                    .filter(|pattern| pattern.kind == crate::portal::filters::FilterKind::MimeType)
                    .map(|pattern| pattern.pattern.clone())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        let mime_matcher = (!mime_patterns.is_empty())
            .then(|| crate::native::ffi::new_mime_filter_matcher(&mime_patterns));
        let mime_matches = |file_name: &str, _: &crate::portal::filters::Filter| {
            mime_matcher
                .as_ref()
                .and_then(|matcher| matcher.as_ref())
                .is_some_and(|matcher| matcher.matches(file_name))
        };
        self.all
            .iter()
            .filter(|e| listing::visible(e, show_hidden || !honour_hidden, show_backup, &filter))
            .filter(|e| !dir_only || e.is_dir)
            .filter(|entry| {
                portal_filter_matches_entry(entry, self.portal_filter.as_ref(), &mime_matches)
            })
            .cloned()
            .collect()
    }

    fn refilter(mut self: Pin<&mut Self>, reset: bool) {
        let rows = self.visible_rows();
        self.as_mut().apply_rows(rows, reset);
    }
    fn update_location_props(mut self: Pin<&mut Self>) {
        let loc = self.loc.clone();
        let (title, crumbs): (String, Vec<Crumb>) = match &loc {
            Loc::Dir(p) => {
                let name = if *p == util::home() {
                    "Home".to_string()
                } else if let Some(label) = phone_mount_for_path(p)
                    .filter(|(root, _)| root == p)
                    .map(|(_, label)| label)
                {
                    label
                } else if let Some((mount_root, label)) = crate::network::gvfs_mount_for_path(p) {
                    if *p == mount_root {
                        label
                    } else {
                        p.file_name()
                            .map(|n| n.to_string_lossy().to_string())
                            .unwrap_or(label)
                    }
                } else {
                    p.file_name()
                        .map(|n| n.to_string_lossy().to_string())
                        .unwrap_or_else(|| "/".into())
                };
                let mut c = dir_crumbs(p);
                // The rest of the trail shows as faded crumbs, as far as
                // its folders still exist.
                if let Some(rest) = self.trail.as_ref().and_then(|t| t.strip_prefix(p).ok()) {
                    let mut cur = p.clone();
                    for comp in rest.components() {
                        cur.push(comp);
                        if !cur.is_dir() {
                            break;
                        }
                        let mut cb = crumb(
                            &comp.as_os_str().to_string_lossy(),
                            &cur.to_string_lossy(),
                            "folder",
                            "folder",
                            false,
                        );
                        cb.is_forward = true;
                        c.push(cb);
                    }
                }
                (name, c)
            }
            Loc::Mtp(location) => (
                location.title(),
                location
                    .breadcrumbs()
                    .into_iter()
                    .enumerate()
                    .map(|(index, (name, path))| {
                        crumb(
                            &name,
                            &path,
                            if index == 0 {
                                "device-mobile"
                            } else {
                                "folder"
                            },
                            if index == 0 {
                                "phone-symbolic"
                            } else {
                                "folder"
                            },
                            index == 0,
                        )
                    })
                    .collect(),
            ),
            Loc::Trash => (
                "Trash".into(),
                vec![crumb(
                    "Trash",
                    "trash:///",
                    "trash",
                    "user-trash-symbolic",
                    true,
                )],
            ),
            Loc::Recent => (
                "Recent".into(),
                vec![crumb(
                    "Recent",
                    "recent:///",
                    "clock",
                    "document-open-recent-symbolic",
                    true,
                )],
            ),
            Loc::Starred => (
                "Starred".into(),
                vec![crumb(
                    "Starred",
                    "starred:///",
                    "star",
                    "starred-symbolic",
                    true,
                )],
            ),
            Loc::Search { root, .. } => ("Search".into(), dir_crumbs(root)),
            Loc::Archive { file, inner } => {
                let parent = file.parent().unwrap_or(Path::new("/"));
                let mut c = dir_crumbs(parent);
                let fname = file
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_default();
                c.push(crumb(
                    &fname,
                    &Loc::Archive {
                        file: file.clone(),
                        inner: String::new(),
                    }
                    .to_string(),
                    "file-zip",
                    "package-x-generic",
                    false,
                ));
                let mut acc = String::new();
                for part in inner.split('/').filter(|s| !s.is_empty()) {
                    if !acc.is_empty() {
                        acc.push('/');
                    }
                    acc.push_str(part);
                    c.push(crumb(
                        part,
                        &Loc::Archive {
                            file: file.clone(),
                            inner: acc.clone(),
                        }
                        .to_string(),
                        "folder",
                        "folder",
                        false,
                    ));
                }
                let title = if inner.is_empty() {
                    fname
                } else {
                    inner.rsplit('/').next().unwrap_or(inner).to_string()
                };
                (title, c)
            }
        };
        let path = loc.to_string();
        self.as_mut().set_current_path(QString::from(&*path));
        self.as_mut().set_current_dir_name(QString::from(&*title));
        self.as_mut().set_location_kind(QString::from(loc.kind()));
        self.as_mut().set_breadcrumbs_json(QString::from(
            &*serde_json::to_string(&crumbs).unwrap_or_default(),
        ));
        let searching = matches!(loc, Loc::Search { .. });
        self.as_mut().set_is_searching_everywhere(searching);
        self.as_mut().set_read_only(
            matches!(loc, Loc::Recent | Loc::Search { .. } | Loc::Starred)
                || matches!(&loc, Loc::Archive { file, .. } if !crate::zipedit::editable(file))
                || matches!(&loc, Loc::Mtp(location) if location.storage().is_none()),
        );
        let (b, f) = (!self.back.is_empty(), !self.forward.is_empty());
        self.as_mut().set_can_go_back(b);
        self.as_mut().set_can_go_forward(f);
        // Watch what we show.
        let watch: Option<PathBuf> = match &loc {
            Loc::Dir(p) => Some(p.clone()),
            Loc::Trash => Some(trash::home_trash().join("files")),
            _ => None,
        };
        if let Some(w) = self.watcher.as_ref() {
            match watch {
                Some(p) => w.watch(&p),
                None => w.unwatch(),
            }
        }
    }

    fn go_to(mut self: Pin<&mut Self>, loc: Loc, push_history: bool) {
        // Going to the folder a search was started from only closes the search.
        let closes_search = self.before_search.as_ref() == Some(&loc);
        if push_history && loc != self.loc && !closes_search {
            let current = self.history_key();
            let back = &mut self.as_mut().rust_mut().back;
            if back.last() != Some(&current) {
                back.push(current);
            }
            if back.len() > 100 {
                back.remove(0);
            }
            self.as_mut().rust_mut().forward.clear();
        }
        if !matches!(loc, Loc::Search { .. }) {
            self.as_mut().rust_mut().before_search = None;
            if self.searching().to_owned() {
                self.as_mut().set_searching(false);
            }
            if !self.search_query().is_empty() {
                self.as_mut().set_search_query(QString::default());
            }
        }
        if let Loc::Dir(prev) = &self.loc {
            if !matches!(&loc, Loc::Dir(next) if next == prev) {
                crate::native::ffi::cancel_thumbnails_for_dir(&prev.to_string_lossy());
            }
        }
        if let Loc::Dir(p) = &loc {
            state::record_visit(&p.to_string_lossy());
            // Other places (search, trash, archives) leave the trail alone.
            let from = match &self.loc {
                Loc::Dir(from) => Some(from.as_path()),
                _ => None,
            };
            let trail = next_trail(self.trail.as_deref(), from, p);
            self.as_mut().rust_mut().trail = Some(trail);
        }
        self.as_mut().rust_mut().loc = loc;
        if !self.filter_text().is_empty() {
            self.as_mut().set_filter_text(QString::default());
        }
        // Clear old entries before emitting current_pathChanged so per-folder
        // view preference sync does not resort or diff the departed directory.
        if !self.all.is_empty() || !self.rows.is_empty() {
            self.as_mut().rust_mut().all.clear();
            self.as_mut().apply_rows(Vec::new(), true);
        }
        self.as_mut().update_location_props();
        self.start_scan(true);
    }

    /// The current location as kept in the history and saved tabs. A search
    /// is kept whole, so going back from a result returns to the results.
    fn history_key(&self) -> String {
        let Loc::Search {
            root,
            everywhere,
            query,
            contents,
            criteria,
        } = &self.loc
        else {
            return self.loc.to_string();
        };
        let from = self.before_search.as_ref().map(|l| l.to_string());
        let v = serde_json::json!({
            "root": root, "everywhere": everywhere, "query": query,
            "contents": contents, "criteria": criteria, "from": from,
        });
        format!("{SEARCH_KEY}{v}")
    }

    /// Runs the search `history_key` saved. False if `key` is not one or the
    /// folder it was started from is gone.
    fn reopen_search(mut self: Pin<&mut Self>, key: &str) -> bool {
        let Some((loc, from)) = parse_search_key(key) else {
            return false;
        };
        self.as_mut().rust_mut().before_search = Some(from);
        self.start_search(loc);
        true
    }

    /// Lists the current location on a worker thread.
    fn start_scan(mut self: Pin<&mut Self>, reset: bool) {
        let gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        let gen_ref = self.generation.clone();
        let loc = self.loc.clone();
        let spec = self.sort_spec();
        // The cached listing can be large: only copy it when browsing an archive.
        let archive_cache = if matches!(loc, Loc::Archive { .. }) {
            self.archive_cache.clone()
        } else {
            None
        };
        let thread = self.qt_thread();
        self.as_mut().rust_mut().last_dir_size_key = None;
        self.dir_size_lane.cancel();
        self.sel_size_lane.cancel();
        self.as_mut().set_loading(true);
        self.as_mut().set_directory_size_text(QString::default());
        self.as_mut()
            .set_directory_size_state(QString::from("calculating"));
        if !reset && !self.selection_size_state().is_empty() {
            self.as_mut().set_selection_size_text(QString::default());
            self.as_mut()
                .set_selection_size_state(QString::from("calculating"));
        }
        if reset {
            self.as_mut().set_selection_size_text(QString::default());
            self.as_mut().set_selection_size_state(QString::default());
            // Show the new location right away instead of the old rows.
            if !self.all.is_empty() || !self.rows.is_empty() {
                self.as_mut().rust_mut().all.clear();
                self.as_mut().apply_rows(Vec::new(), true);
            }
        }
        let started = std::time::Instant::now();
        std::thread::spawn(move || {
            let cancelled = || gen_ref.load(Ordering::SeqCst) != gen;
            let mut new_cache = None;
            let result: Result<Vec<Entry>, String> = match &loc {
                Loc::Dir(p) => listing::scan(p, &cancelled)
                    .and_then(|entries| {
                        match entries
                            .is_empty()
                            .then(|| crate::nectarlink::offline_reason(p))
                            .flatten()
                        {
                            Some(reason) => Err(std::io::Error::other(reason)),
                            None => Ok(entries),
                        }
                    })
                    .map_err(|e| match e.kind() {
                        std::io::ErrorKind::PermissionDenied => {
                            Message::key(MessageKey::PaneErrorPermission).to_string()
                        }
                        std::io::ErrorKind::NotFound => {
                            Message::key(MessageKey::PaneErrorNotfound).to_string()
                        }
                        _ => crate::kdeconnect::offline_reason(p).unwrap_or_else(|| e.to_string()),
                    }),
                Loc::Trash => Ok(trash::list()
                    .into_iter()
                    .filter_map(|it| {
                        let name = it.original.file_name()?.to_string_lossy().to_string();
                        let mut e = listing::entry_for(&it.trashed, &name, &HashSet::new())?;
                        e.is_hidden = false;
                        e.detail = it
                            .original
                            .parent()
                            .map(|p| p.to_string_lossy().to_string())
                            .unwrap_or_default();
                        Some(e)
                    })
                    .collect()),
                Loc::Mtp(location) => crate::mtp::list(location),
                Loc::Recent => Ok(listing::entries_for_paths(&xdg::recent_files(300))),
                Loc::Starred => Ok(listing::entries_for_paths(&xdg::starred())),
                Loc::Search { .. } => Ok(Vec::new()),
                Loc::Archive { file, inner } => {
                    // Seconds are too coarse: two edits can land in one.
                    let mtime = std::fs::metadata(file)
                        .map(|m| {
                            use std::os::unix::fs::MetadataExt;
                            (m.ino(), m.mtime(), m.mtime_nsec())
                        })
                        .unwrap_or_default();
                    let entries = match archive_cache {
                        Some((f, m, e)) if f == *file && m == mtime => Ok(e),
                        _ => archive::list(file, "").map_err(|e| e.to_string()),
                    };
                    entries.map(|entries| {
                        new_cache = Some((file.clone(), mtime, entries.clone()));
                        archive_children(file, inner, &entries)
                    })
                }
            };
            if cancelled() {
                return;
            }
            let date_ctx = listing::DateGroupContext::new(0);
            let result = result.map(|mut v| {
                if !matches!(loc, Loc::Recent | Loc::Search { .. }) || spec.group_by != "none" {
                    listing::sort_with_ctx(&mut v, &spec, &date_ctx);
                }
                v.into_iter().map(Arc::new).collect::<Vec<_>>()
            });
            let _ = thread.queue(move |mut pane| {
                if pane.generation.load(Ordering::SeqCst) != gen {
                    return;
                }
                if new_cache.is_some() {
                    pane.as_mut().rust_mut().archive_cache = new_cache;
                }
                // Space watcher refreshes to twice the scan time, so a big
                // folder that keeps changing (a long copy into it) still
                // finishes its scans instead of restarting them forever.
                if let Some(w) = pane.watcher.as_ref() {
                    let ms = (started.elapsed().as_millis() as u64 * 2).clamp(250, 10_000);
                    w.min_interval_ms.store(ms, Ordering::Relaxed);
                }
                match result {
                    Ok(entries) => {
                        if !pane.error_text().is_empty() {
                            pane.as_mut().set_error_text(QString::default());
                        }
                        pane.as_mut().rust_mut().date_ctx = date_ctx;
                        pane.as_mut().rust_mut().all = entries;
                        pane.as_mut().refilter(reset);
                    }
                    Err(msg) => {
                        pane.as_mut().rust_mut().all.clear();
                        pane.as_mut().refilter(true);
                        pane.as_mut().set_error_text(QString::from(&*msg));
                    }
                }
                pane.as_mut().set_loading(false);
                pane.as_mut().update_directory_size_total();
                pane.as_mut().loaded();
                pane.as_mut().trigger_metadata_load();
            });
        });
    }

    pub fn set_path(self: Pin<&mut Self>, path: &QString) -> bool {
        let p_str = path.to_string();
        if p_str.trim().is_empty() {
            return false;
        }
        let loc = Loc::parse(&p_str).or_else(|| {
            if let Some(cur) = self.base_folder() {
                let joined = cur.join(p_str.trim());
                if let Ok(canon) = joined.canonicalize() {
                    Loc::parse(&canon.to_string_lossy())
                } else if joined.is_dir() {
                    Some(Loc::Dir(joined))
                } else {
                    None
                }
            } else {
                None
            }
        });
        let Some(loc) = loc else { return false };
        if loc == self.loc && !matches!(loc, Loc::Search { .. }) {
            self.refresh();
            return true;
        }
        self.go_to(loc, true);
        true
    }

    /// The real folder this pane is in, also while its search results show.
    fn base_folder(&self) -> Option<&PathBuf> {
        let loc = match &self.loc {
            Loc::Search { .. } => self.before_search.as_ref()?,
            loc => loc,
        };
        match loc {
            Loc::Dir(p) => Some(p),
            _ => None,
        }
    }

    pub fn typed_file(&self, text: &QString) -> QString {
        let text = text.to_string();
        let text = text.trim();
        let path = if let Some(rest) = text.strip_prefix("file://") {
            trash::decode_path(rest)
        } else if let Some(rest) = text.strip_prefix("~/") {
            util::home().join(rest)
        } else {
            match self.base_folder() {
                Some(cur) => cur.join(text),
                None => PathBuf::from(text),
            }
        };
        if !path.is_absolute() || !path.exists() || path.is_dir() {
            return QString::default();
        }
        // Resolves "..", but not the file itself: a link should be shown
        // where it is, not where it points.
        let folder = path.parent().and_then(|p| p.canonicalize().ok());
        match (folder, path.file_name()) {
            (Some(folder), Some(name)) => QString::from(&*folder.join(name).to_string_lossy()),
            _ => QString::default(),
        }
    }

    pub fn navigate_up(self: Pin<&mut Self>) {
        let up = match &self.loc {
            Loc::Dir(p) => p.parent().map(|x| Loc::Dir(x.to_path_buf())),
            Loc::Mtp(location) => location.parent().map(Loc::Mtp),
            Loc::Archive { file, inner } if inner.is_empty() => {
                file.parent().map(|x| Loc::Dir(x.to_path_buf()))
            }
            Loc::Archive { file, inner } => Some(Loc::Archive {
                file: file.clone(),
                inner: inner
                    .rsplit_once('/')
                    .map(|(a, _)| a.to_string())
                    .unwrap_or_default(),
            }),
            Loc::Search { .. } => self.before_search.clone(),
            _ => Some(Loc::Dir(util::home())),
        };
        if let Some(l) = up {
            self.go_to(l, true);
        }
    }

    fn jump(mut self: Pin<&mut Self>, forward: bool) {
        loop {
            let next = if forward {
                self.as_mut().rust_mut().forward.pop()
            } else {
                self.as_mut().rust_mut().back.pop()
            };
            let Some(next) = next else { break };
            // Skip entries that no longer exist (deleted folders).
            let loc = Loc::parse(&next);
            if loc.is_none() && parse_search_key(&next).is_none() {
                continue;
            }
            let current = self.history_key();
            if forward {
                self.as_mut().rust_mut().back.push(current);
            } else {
                self.as_mut().rust_mut().forward.push(current);
            }
            match loc {
                Some(loc) => self.go_to(loc, false),
                None => {
                    self.reopen_search(&next);
                }
            }
            return;
        }
        self.update_location_props();
    }

    pub fn go_back(self: Pin<&mut Self>) {
        self.jump(false);
    }

    pub fn go_forward(self: Pin<&mut Self>) {
        self.jump(true);
    }

    pub fn refresh(self: Pin<&mut Self>) {
        self.refresh_impl(false);
    }

    pub fn refresh_with_reset(self: Pin<&mut Self>) {
        self.refresh_impl(true);
    }

    fn refresh_impl(self: Pin<&mut Self>, reset: bool) {
        match self.loc.clone() {
            Loc::Search { .. } => self.run_search(),
            Loc::Dir(p) if !p.is_dir() => {
                // The folder vanished: go to the nearest existing parent.
                let mut up = p.clone();
                while !up.is_dir() {
                    if !up.pop() {
                        up = util::home();
                        break;
                    }
                }
                self.go_to(Loc::Dir(up), false);
            }
            _ => self.start_scan(reset),
        }
    }

    pub fn open_trash(self: Pin<&mut Self>) {
        self.go_to(Loc::Trash, true);
    }

    pub fn open_recent(self: Pin<&mut Self>) {
        self.go_to(Loc::Recent, true);
    }

    pub fn open_starred(self: Pin<&mut Self>) {
        self.go_to(Loc::Starred, true);
    }
    pub fn search(mut self: Pin<&mut Self>, query: &QString, scope: &QString, contents: bool) {
        self.as_mut()
            .search_impl(query, scope, contents, &QString::default());
    }

    pub fn search_advanced(
        mut self: Pin<&mut Self>,
        query: &QString,
        scope: &QString,
        contents: bool,
        criteria_json: &QString,
    ) {
        self.as_mut()
            .search_impl(query, scope, contents, criteria_json);
    }

    fn search_impl(
        mut self: Pin<&mut Self>,
        query: &QString,
        scope: &QString,
        contents: bool,
        criteria_json: &QString,
    ) {
        let everywhere = scope.to_string() == "home";
        let root = match self.base_folder() {
            _ if everywhere => util::home(),
            Some(folder) => folder.clone(),
            // Phones, archives, the trash and other lists have no folder tree
            // to walk, so only what they list can be matched.
            None => {
                self.as_mut().clear_search();
                self.as_mut().set_filter_text(query.clone());
                self.refilter(true);
                return;
            }
        };
        let q = query.to_string();
        let criteria = criteria_json.to_string();
        if q.trim().is_empty() && !parse_criteria(&criteria).narrows() {
            return self.clear_search();
        }
        if !matches!(self.loc, Loc::Search { .. }) {
            let prev = self.loc.clone();
            self.as_mut().rust_mut().before_search = Some(prev);
        }
        self.start_search(Loc::Search {
            root,
            everywhere,
            query: q,
            contents,
            criteria,
        });
    }

    fn start_search(mut self: Pin<&mut Self>, loc: Loc) {
        let Loc::Search { query, .. } = &loc else {
            return;
        };
        let query = QString::from(&**query);
        let entering = !matches!(self.loc, Loc::Search { .. });
        self.as_mut().rust_mut().loc = loc;
        self.as_mut().set_search_query(query);
        self.as_mut().update_location_props();
        // After the location is known to be a search: the search box follows
        // the filter only while there is none.
        if !self.filter_text().is_empty() {
            self.as_mut().set_filter_text(QString::default());
        }
        // Views apply their own sort order when the location changes, which
        // is not the user sorting these results.
        if entering {
            self.as_mut().rust_mut().results_sorted = false;
        }
        self.run_search();
    }

    /// Best match first, unless the user asked for another order.
    fn order_results(&self, all: &mut [Arc<Entry>]) {
        let spec = self.sort_spec();
        if spec.group_by != "none" || self.results_sorted {
            listing::sort_with_ctx(all, &spec, &self.date_ctx);
        } else if let Loc::Search {
            root,
            everywhere,
            query,
            ..
        } = &self.loc
        {
            let near = (!everywhere).then_some(root.as_path());
            crate::search::rank(all, near, query);
        }
    }

    pub fn search_spec(&self) -> QString {
        let Loc::Search {
            query,
            everywhere,
            criteria,
            ..
        } = &self.loc
        else {
            return QString::default();
        };
        let v = serde_json::json!({
            "text": query, "everywhere": everywhere, "criteria": criteria,
        });
        QString::from(&*v.to_string())
    }

    fn run_search(mut self: Pin<&mut Self>) {
        let Loc::Search {
            root,
            query,
            contents,
            criteria,
            ..
        } = self.loc.clone()
        else {
            return;
        };
        let criteria = parse_criteria(&criteria);
        let gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        let gen_ref = self.generation.clone();
        let show_hidden = *self.show_hidden();
        let thread = self.qt_thread();
        // The rows on screen stay until the first batch replaces them, so
        // results don't blink away with every letter typed.
        self.as_mut().set_searching(true);
        self.as_mut().set_loading(true);
        std::thread::spawn(move || {
            let cancelled = || gen_ref.load(Ordering::SeqCst) != gen;
            let shallow = crate::search::is_shallow(&root);
            let mut first = true;
            let q = crate::search::Query {
                text: query,
                root,
                show_hidden,
                contents,
                max_results: 2000,
            };
            let t = thread.clone();
            crate::search::run_with(&q, &criteria, &cancelled, &mut |mut batch: Vec<Entry>| {
                let replace = std::mem::take(&mut first);
                let _ = t.queue(move |mut pane| {
                    if pane.generation.load(Ordering::SeqCst) != gen {
                        return;
                    }
                    let mut all = std::mem::take(&mut pane.as_mut().rust_mut().all);
                    if replace {
                        all.clear();
                        pane.as_mut().set_search_shallow(shallow);
                    }
                    all.extend(batch.drain(..).map(Arc::new));
                    if state::get_bool("disambiguate_duplicates", true) {
                        listing::disambiguate_shared(&mut all);
                    }
                    pane.order_results(&mut all);
                    pane.as_mut().rust_mut().all = all;
                    pane.as_mut().refilter(replace);
                });
            });
            let _ = thread.queue(move |mut pane| {
                if pane.generation.load(Ordering::SeqCst) != gen {
                    return;
                }
                pane.as_mut().set_searching(false);
                pane.as_mut().set_loading(false);
                pane.as_mut().update_directory_size_total();
                pane.as_mut().loaded();
                pane.as_mut().trigger_metadata_load();
            });
        });
    }

    pub fn clear_search(mut self: Pin<&mut Self>) {
        if let Some(prev) = self.as_mut().rust_mut().before_search.take() {
            self.go_to(prev, false);
        } else if !self.search_query().is_empty() {
            self.as_mut().set_search_query(QString::default());
        }
    }

    pub fn set_filter(mut self: Pin<&mut Self>, text: &QString) {
        if *self.filter_text() == *text {
            return;
        }
        self.as_mut().set_filter_text(text.clone());
        self.refilter(false);
    }

    pub fn set_picker_rules(mut self: Pin<&mut Self>, filter_json: &QString, dir_only: bool) {
        if *self.portal_filter_json() == *filter_json && *self.dir_only() == dir_only {
            return;
        }
        let parsed_filter = crate::portal::filters::Filter::parse(&filter_json.to_string());
        self.as_mut().rust_mut().portal_filter = parsed_filter;
        self.as_mut().set_portal_filter_json(filter_json.clone());
        self.as_mut().set_dir_only(dir_only);
        self.as_mut().refilter(false);
    }

    pub fn toggle_show_hidden(mut self: Pin<&mut Self>) {
        let v = !*self.show_hidden();
        self.as_mut().set_show_hidden(v);
        state::set_bool("show_hidden", v);
        if matches!(self.loc, Loc::Search { .. }) {
            // Hidden files were skipped by the search, not just not shown.
            self.run_search();
        } else {
            self.refilter(true);
        }
    }

    pub fn toggle_show_backup(mut self: Pin<&mut Self>) {
        let v = !*self.show_backup();
        self.as_mut().set_show_backup(v);
        state::set_bool("show_backup", v);
        self.refilter(true);
    }

    fn resort(mut self: Pin<&mut Self>) {
        let date_ctx = listing::DateGroupContext::new(0);
        self.as_mut().rust_mut().date_ctx = date_ctx;
        let spec = self.sort_spec();
        let mut all = std::mem::take(&mut self.as_mut().rust_mut().all);
        if crate::metadata::is_extra_column(&spec.key) {
            let key = spec.key.clone();
            let asc = spec.ascending;
            let folder_pos = spec.folders.clone();
            let cache = &self.meta_cache;
            all.sort_by(|a, b| {
                if folder_pos == "first" && a.is_dir != b.is_dir {
                    return if a.is_dir {
                        std::cmp::Ordering::Less
                    } else {
                        std::cmp::Ordering::Greater
                    };
                }
                if folder_pos == "last" && a.is_dir != b.is_dir {
                    return if a.is_dir {
                        std::cmp::Ordering::Greater
                    } else {
                        std::cmp::Ordering::Less
                    };
                }
                let va = cache
                    .get(&a.path)
                    .and_then(|m| m.get(&key))
                    .map(String::as_str)
                    .unwrap_or("");
                let vb = cache
                    .get(&b.path)
                    .and_then(|m| m.get(&key))
                    .map(String::as_str)
                    .unwrap_or("");
                // Empty metadata values always sort last regardless of direction.
                match (va.is_empty(), vb.is_empty()) {
                    (true, false) => return std::cmp::Ordering::Greater,
                    (false, true) => return std::cmp::Ordering::Less,
                    (true, true) => return a.name_lower.cmp(&b.name_lower),
                    (false, false) => {}
                }
                let ord = match (va.parse::<f64>(), vb.parse::<f64>()) {
                    (Ok(na), Ok(nb)) => na.partial_cmp(&nb).unwrap_or(std::cmp::Ordering::Equal),
                    _ => va.to_lowercase().cmp(&vb.to_lowercase()),
                };
                let ord = if asc { ord } else { ord.reverse() };
                ord.then_with(|| a.name_lower.cmp(&b.name_lower))
            });
        } else if matches!(self.loc, Loc::Search { .. }) {
            self.order_results(&mut all);
        } else {
            listing::sort_with_ctx(&mut all, &spec, &date_ctx);
        }
        self.as_mut().rust_mut().all = all;
        self.refilter(true);
    }

    fn trigger_metadata_load(self: Pin<&mut Self>) {
        if self.extra_columns.is_empty()
            || !matches!(
                self.loc,
                Loc::Dir(_) | Loc::Recent | Loc::Starred | Loc::Search { .. }
            )
        {
            return;
        }
        let cols = self.extra_columns.clone();
        let paths: Vec<String> = self.all.iter().map(|e| e.path.clone()).collect();
        if paths.is_empty() {
            return;
        }
        let gen = self.meta_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let meta_gen = self.meta_generation.clone();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let extracted = crate::metadata::extract_batch(&paths, &cols);
            let _ = thread.queue(move |mut pane| {
                if meta_gen.load(Ordering::SeqCst) != gen {
                    return;
                }
                pane.as_mut().rust_mut().meta_cache = extracted;
                let rev = *pane.meta_revision() + 1;
                pane.as_mut().set_meta_revision(rev);
                let sort_key = pane.sort_by().to_string();
                if crate::metadata::is_extra_column(&sort_key) {
                    pane.as_mut().resort();
                }
            });
        });
    }

    pub fn set_extra_columns(mut self: Pin<&mut Self>, keys_json: &QString) {
        let parsed: Vec<String> = serde_json::from_str::<Vec<String>>(&keys_json.to_string())
            .unwrap_or_default()
            .into_iter()
            .filter(|k| crate::metadata::is_extra_column(k))
            .collect();
        if self.extra_columns == parsed {
            return;
        }
        self.as_mut().rust_mut().extra_columns = parsed;
        if self.extra_columns.is_empty() {
            self.as_mut().rust_mut().meta_cache.clear();
            let rev = *self.meta_revision() + 1;
            self.as_mut().set_meta_revision(rev);
        } else {
            self.trigger_metadata_load();
        }
    }

    pub fn entry_meta(&self, path: &QString, key: &QString) -> QString {
        let p = path.to_string();
        let k = key.to_string();
        self.meta_cache
            .get(&p)
            .and_then(|m| m.get(&k))
            .map(|v| QString::from(v.as_str()))
            .unwrap_or_default()
    }

    pub fn all_columns_json(&self) -> QString {
        QString::from(&*crate::metadata::catalog_json())
    }

    pub fn set_group(mut self: Pin<&mut Self>, group_by: &QString, ascending: bool) {
        self.as_mut().set_group_by(group_by.clone());
        self.as_mut().set_group_ascending(ascending);
        state::set("group_by", &group_by.to_string());
        state::set_bool("group_ascending", ascending);
        self.resort();
    }

    pub fn toggle_group_order(mut self: Pin<&mut Self>) {
        let v = !*self.group_ascending();
        self.as_mut().set_group_ascending(v);
        state::set_bool("group_ascending", v);
        self.resort();
    }

    pub fn set_sort(mut self: Pin<&mut Self>, key: &QString, ascending: bool) {
        self.as_mut().set_sort_by(key.clone());
        self.as_mut().set_sort_ascending(ascending);
        state::set("sort_by", &key.to_string());
        state::set_bool("sort_ascending", ascending);
        self.as_mut().rust_mut().results_sorted = true;
        self.resort();
    }

    pub fn toggle_sort_order(mut self: Pin<&mut Self>) {
        let v = !*self.sort_ascending();
        self.as_mut().set_sort_ascending(v);
        state::set_bool("sort_ascending", v);
        self.as_mut().rust_mut().results_sorted = true;
        self.resort();
    }

    pub fn change_folder_position(mut self: Pin<&mut Self>, position: &QString) {
        self.as_mut().set_folder_position(position.clone());
        state::set("folder_position", &position.to_string());
        self.resort();
    }

    pub fn set_view(mut self: Pin<&mut Self>, mode: &QString) {
        self.as_mut().set_view_mode(mode.clone());
        state::set("view_mode", &mode.to_string());
    }

    /// Applies per-directory view preferences in one batch so switching folders
    /// triggers at most one resort/refilter instead of one per setting.
    pub fn apply_view_prefs(mut self: Pin<&mut Self>, prefs_json: &QString) {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&prefs_json.to_string()) else {
            return;
        };
        let transient = v
            .get("transient")
            .and_then(|x| x.as_bool())
            .unwrap_or(false);
        let mut need_resort = false;
        let mut hidden_changed = false;

        if let Some(view) = v.get("view").and_then(|x| x.as_str()) {
            if self.view_mode().to_string() != view {
                self.as_mut().set_view_mode(QString::from(view));
                if !transient {
                    state::set("view_mode", view);
                }
            }
        }

        let next_sort = v
            .get("sort")
            .and_then(|x| x.as_str())
            .map(str::to_string)
            .unwrap_or_else(|| self.sort_by().to_string());
        let next_sort_asc = v
            .get("sortAsc")
            .and_then(|x| x.as_bool())
            .unwrap_or(*self.sort_ascending());
        if self.sort_by().to_string() != next_sort || *self.sort_ascending() != next_sort_asc {
            self.as_mut().set_sort_by(QString::from(&*next_sort));
            self.as_mut().set_sort_ascending(next_sort_asc);
            state::set("sort_by", &next_sort);
            state::set_bool("sort_ascending", next_sort_asc);
            self.as_mut().rust_mut().results_sorted = true;
            need_resort = true;
        }

        let next_group = v
            .get("group")
            .and_then(|x| x.as_str())
            .map(str::to_string)
            .unwrap_or_else(|| self.group_by().to_string());
        let next_group_asc = v
            .get("groupAsc")
            .and_then(|x| x.as_bool())
            .unwrap_or(*self.group_ascending());
        if self.group_by().to_string() != next_group || *self.group_ascending() != next_group_asc {
            self.as_mut().set_group_by(QString::from(&*next_group));
            self.as_mut().set_group_ascending(next_group_asc);
            state::set("group_by", &next_group);
            state::set_bool("group_ascending", next_group_asc);
            need_resort = true;
        }

        if let Some(folders) = v.get("folders").and_then(|x| x.as_str()) {
            if self.folder_position().to_string() != folders {
                self.as_mut().set_folder_position(QString::from(folders));
                state::set("folder_position", folders);
                need_resort = true;
            }
        }

        if let Some(hidden) = v.get("hidden").and_then(|x| x.as_bool()) {
            if *self.show_hidden() != hidden {
                self.as_mut().set_show_hidden(hidden);
                state::set_bool("show_hidden", hidden);
                hidden_changed = true;
            }
        }

        if hidden_changed && matches!(self.loc, Loc::Search { .. }) {
            self.run_search();
        } else if need_resort {
            if !self.all.is_empty() {
                self.resort();
            }
        } else if hidden_changed && !self.all.is_empty() {
            self.refilter(true);
        }
    }

    pub fn toggle_view_mode(self: Pin<&mut Self>) {
        let cur = self.view_mode().to_string();
        let next = match cur.as_str() {
            "grid" => "list",
            "list" => "bookshelf",
            "bookshelf" => "grid",
            _ => "grid",
        };
        self.set_view(&QString::from(next));
    }

    pub fn reload_starred(mut self: Pin<&mut Self>) {
        let set: HashSet<String> = xdg::starred()
            .into_iter()
            .map(|p| p.to_string_lossy().to_string())
            .collect();
        self.as_mut().rust_mut().starred = set;
        if matches!(self.loc, Loc::Starred) {
            return self.start_scan(false);
        }
        let n = self.rows.len() as i32;
        if n > 0 {
            let root = QModelIndex::default();
            let a = self.index(0, 0, &root);
            let b = self.index(n - 1, 0, &root);
            let mut roles = QList::<i32>::default();
            roles.append(ROLE_BASE + 16);
            self.as_mut().data_changed(&a, &b, &roles);
        }
    }
    pub fn get_state(&self) -> QString {
        let loc = match (&self.loc, &self.before_search) {
            (Loc::Search { .. }, Some(prev)) => prev.to_string(),
            _ => self.loc.to_string(),
        };
        let mut v =
            serde_json::json!({ "location": loc, "back": self.back, "forward": self.forward });
        if let Some(trail) = &self.trail {
            v["trail"] = trail.to_string_lossy().into_owned().into();
        }
        if matches!(self.loc, Loc::Search { .. }) {
            v["search"] = self.history_key().into();
        } else if !self.filter_text().is_empty() {
            v["filter"] = self.filter_text().to_string().into();
        }
        QString::from(&*v.to_string())
    }

    pub fn restore_state(mut self: Pin<&mut Self>, state_json: &QString) {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(&state_json.to_string()) else {
            return;
        };
        let list = |k: &str| -> Vec<String> {
            v.get(k)
                .and_then(|x| x.as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(|s| s.as_str().map(String::from))
                        .collect()
                })
                .unwrap_or_default()
        };
        self.as_mut().rust_mut().back = list("back");
        self.as_mut().rust_mut().forward = list("forward");
        let loc = v
            .get("location")
            .and_then(|l| l.as_str())
            .and_then(Loc::parse)
            .unwrap_or_else(|| Loc::Dir(util::home()));
        let text = |k: &str| v.get(k).and_then(|x| x.as_str());
        // Replaces the trail of the tab that had this pane before.
        let trail = text("trail").map(PathBuf::from).or_else(|| match &loc {
            Loc::Dir(p) => Some(p.clone()),
            _ => None,
        });
        self.as_mut().rust_mut().trail = trail;
        if let Some(key) = text("search") {
            if self.as_mut().reopen_search(key) {
                return;
            }
        }
        self.as_mut().go_to(loc, false);
        if let Some(filter) = text("filter") {
            self.set_filter(&QString::from(filter));
        }
    }
    pub fn path_at(&self, row: i32) -> QString {
        self.rows
            .get(row.max(0) as usize)
            .map(|e| QString::from(&*e.path))
            .unwrap_or_default()
    }

    pub fn item_json(&self, row: i32) -> QString {
        match self.rows.get(row.max(0) as usize).filter(|_| row >= 0) {
            Some(e) => QString::from(
                &*entry_json(
                    e,
                    self.starred.contains(&e.path),
                    &self.date_ctx,
                    &self.group_by().to_string(),
                )
                .to_string(),
            ),
            None => QString::from("{}"),
        }
    }

    pub fn paths_for_rows(&self, rows: &QString) -> QString {
        let idx: Vec<i64> = serde_json::from_str(&rows.to_string()).unwrap_or_default();
        let paths: Vec<&str> = idx
            .into_iter()
            .filter(|i| *i >= 0)
            .filter_map(|i| self.rows.get(i as usize))
            .map(|e| e.path.as_str())
            .collect();
        QString::from(&*serde_json::to_string(&paths).unwrap_or_else(|_| "[]".into()))
    }

    pub fn row_of(&self, path: &QString) -> i32 {
        let p = path.to_string();
        self.rows
            .iter()
            .position(|e| e.path == p)
            .map(|i| i as i32)
            .unwrap_or(-1)
    }

    pub fn rows_matching(&self, pattern: &QString) -> QString {
        let pat = pattern.to_string().to_lowercase();
        let rows: Vec<usize> = self
            .rows
            .iter()
            .enumerate()
            // Names are stored pre-lowercased; no per-row copies here.
            .filter(|(_, e)| glob_match(&pat, &e.name_lower))
            .map(|(i, _)| i)
            .collect();
        QString::from(&*serde_json::to_string(&rows).unwrap_or_else(|_| "[]".into()))
    }
}

impl qobject::LoafEngine {
    pub fn filter_existing(&self, paths_json: &QString) -> QString {
        let wanted: Vec<String> = serde_json::from_str(&paths_json.to_string()).unwrap_or_default();
        let shown: HashSet<&str> = self.rows.iter().map(|e| e.path.as_str()).collect();
        let kept: Vec<&String> = wanted
            .iter()
            .filter(|p| shown.contains(p.as_str()))
            .collect();
        QString::from(&*serde_json::to_string(&kept).unwrap_or_else(|_| "[]".into()))
    }

    pub fn paths_in_range(&self, first: i32, last: i32) -> QString {
        let (a, b) = (
            first.min(last).max(0) as usize,
            first.max(last).max(0) as usize,
        );
        let paths: Vec<&str> = self
            .rows
            .iter()
            .skip(a)
            .take(b.saturating_sub(a) + 1)
            .map(|e| e.path.as_str())
            .collect();
        QString::from(&*serde_json::to_string(&paths).unwrap_or_else(|_| "[]".into()))
    }

    pub fn groups_json(&self) -> QString {
        if self.group_by().to_string() == "none" {
            return QString::from("[]");
        }
        #[derive(serde::Serialize)]
        struct GroupInfo {
            title: String,
            start: usize,
            count: usize,
        }
        let mut groups: Vec<GroupInfo> = Vec::new();
        let group_by = self.group_by().to_string();
        for (i, entry) in self.rows.iter().enumerate() {
            let label = listing::group_label(entry, &group_by, &self.date_ctx);
            if let Some(last) = groups.last_mut() {
                if last.title == label {
                    last.count += 1;
                    continue;
                }
            }
            groups.push(GroupInfo {
                title: label,
                start: i,
                count: 1,
            });
        }
        QString::from(&*serde_json::to_string(&groups).unwrap_or_else(|_| "[]".into()))
    }

    pub fn date_groups_json(&self) -> QString {
        self.groups_json()
    }

    pub fn items_json_slice(&self, start: i32, count: i32) -> QString {
        if start < 0 || count <= 0 {
            return QString::from("[]");
        }
        let a = start as usize;
        let b = (start + count) as usize;
        let slice: Vec<serde_json::Value> = self
            .rows
            .iter()
            .skip(a)
            .take(b.saturating_sub(a))
            .enumerate()
            .map(|(offset, e)| {
                let mut v = entry_json(
                    e,
                    self.starred.contains(&e.path),
                    &self.date_ctx,
                    &self.group_by().to_string(),
                );
                if let serde_json::Value::Object(ref mut map) = v {
                    map.insert("index".into(), serde_json::Value::from(a + offset));
                }
                v
            })
            .collect();
        QString::from(&*serde_json::to_string(&slice).unwrap_or_else(|_| "[]".into()))
    }

    pub fn bookshelf_json(&self) -> QString {
        let path = self.current_path().to_string();
        QString::from(&*crate::games::bookshelf_json(&path))
    }

    pub fn refresh_bookshelf_metadata(self: Pin<&mut Self>) {
        let path = self.current_path().to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            crate::games::refresh_bookshelf_metadata(std::path::Path::new(&path));
            let _ = thread.queue(move |mut engine| {
                engine.as_mut().bookshelf_changed();
            });
        });
    }

    pub fn game_info_json(&self) -> QString {
        QString::from(&*crate::games::game_info_json(
            &self.current_path().to_string(),
        ))
    }

    pub fn offers_bookshelf(&self) -> bool {
        matches!(self.loc, Loc::Dir(_))
            && crate::games::offers_bookshelf(Path::new(&self.current_path().to_string()))
    }

    pub fn is_home_games(&self) -> bool {
        matches!(self.loc, Loc::Dir(_))
            && crate::games::is_home_games(
                Path::new(&self.current_path().to_string()),
                &util::home(),
            )
    }
}

/// Minimal `*` / `?` wildcard matching (case handled by the caller).
pub fn glob_match(pat: &str, s: &str) -> bool {
    let p: Vec<char> = pat.chars().collect();
    let t: Vec<char> = s.chars().collect();
    let (mut pi, mut ti, mut star, mut mark) = (0usize, 0usize, None::<usize>, 0usize);
    while ti < t.len() {
        let step = if pi < p.len() {
            match_step(&p, pi, t[ti])
        } else {
            None
        };
        if let Some(next) = step {
            pi = next;
            ti += 1;
        } else if pi < p.len() && p[pi] == '*' {
            star = Some(pi);
            mark = ti;
            pi += 1;
        } else if let Some(sp) = star {
            pi = sp + 1;
            mark += 1;
            ti = mark;
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == '*' {
        pi += 1;
    }
    pi == p.len()
}

// One pattern element against one text char, returning the pattern index to
// continue at or None. `?` and `*` are the usual wildcards; `[...]` is an
// fnmatch character class, and an unterminated class degenerates to a
// literal `[`.
fn match_step(p: &[char], pi: usize, c: char) -> Option<usize> {
    match p[pi] {
        '?' => Some(pi + 1),
        '[' => match_class(p, pi, c).or_else(|| if c == '[' { Some(pi + 1) } else { None }),
        ch if ch == c => Some(pi + 1),
        _ => None,
    }
}

// Parses the class starting at `pi` (p[pi] == '[') and matches `c` against
// it: sets `[abc]`, ranges `[a-z]` (a `-` at an edge is literal), negation
// via a leading `!` or `^`, and a `]` first in the set is a literal member.
// Returns the index after the closing `]`, or None when `c` is not in the
// class or the class never closes.
fn match_class(p: &[char], pi: usize, c: char) -> Option<usize> {
    let mut i = pi + 1;
    let negated = matches!(p.get(i), Some('!') | Some('^'));
    if negated {
        i += 1;
    }
    let mut hit = false;
    let mut first = true;
    while i < p.len() && (first || p[i] != ']') {
        first = false;
        if p.get(i + 1) == Some(&'-') && p.get(i + 2).is_some_and(|&ch| ch != ']') {
            if c >= p[i] && c <= p[i + 2] {
                hit = true;
            }
            i += 3;
        } else {
            if c == p[i] {
                hit = true;
            }
            i += 1;
        }
    }
    if i >= p.len() {
        return None; // never closed
    }
    if negated != hit {
        Some(i + 1)
    } else {
        None
    }
}

/// Entries directly inside `inner` of an archive listing.
fn archive_children(file: &Path, inner: &str, entries: &[archive::Entry]) -> Vec<Entry> {
    let prefix = if inner.is_empty() {
        String::new()
    } else {
        format!("{}/", inner)
    };
    let mut out = Vec::new();
    for e in entries {
        let Some(rest) = e.path.strip_prefix(&prefix) else {
            continue;
        };
        if rest.is_empty() || rest.contains('/') {
            continue;
        }
        let (icon, system_icon, category, _) = listing::classify(rest, e.is_dir);
        let modified = parse_stamp(&e.modified);
        out.push(Entry {
            name: rest.to_string(),
            name_lower: rest.to_lowercase(),
            path: Loc::Archive {
                file: file.to_path_buf(),
                inner: e.path.clone(),
            }
            .to_string(),
            is_dir: e.is_dir,
            is_symlink: false,
            is_hidden: rest.starts_with('.'),
            size: e.size,
            modified,
            icon,
            system_icon,
            category,
            thumbable: false,
            detail: String::new(),
            display_name: rest.to_string(),
        });
    }
    out
}

/// "YYYY-MM-DD hh:mm:ss" (local time) -> unix seconds.
fn parse_stamp(s: &str) -> i64 {
    let nums: Vec<i32> = s
        .split(|c: char| !c.is_ascii_digit())
        .filter(|x| !x.is_empty())
        .filter_map(|x| x.parse().ok())
        .collect();
    if nums.len() < 6 {
        return 0;
    }
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    tm.tm_year = nums[0] - 1900;
    tm.tm_mon = nums[1] - 1;
    tm.tm_mday = nums[2];
    tm.tm_hour = nums[3];
    tm.tm_min = nums[4];
    tm.tm_sec = nums[5];
    tm.tm_isdst = -1;
    unsafe { libc::mktime(&mut tm) as i64 }
}

impl cxx_qt::Initialize for qobject::LoafEngine {
    fn initialize(mut self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        let refresh_queued = self.refresh_queued.clone();
        let w = watcher::DirWatcher::new(move || {
            // Thousands of inotify events during a copy must not queue one
            // full rescan each; coalesce them into a single pending refresh.
            if refresh_queued
                .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                .is_ok()
            {
                let flag = refresh_queued.clone();
                let _ = thread.queue(move |pane| {
                    flag.store(false, Ordering::SeqCst);
                    pane.refresh();
                });
            }
        });
        self.as_mut().rust_mut().watcher = w;
        // Start at home; QML restores a session or applies CLI paths later.
        self.as_mut().update_location_props();
        self.start_scan(true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn locations_round_trip() {
        assert_eq!(Loc::parse("trash:///"), Some(Loc::Trash));
        let a = Loc::Archive {
            file: PathBuf::from("/tmp/x y.zip"),
            inner: "a/b".into(),
        };
        assert_eq!(Loc::parse(&a.to_string()), Some(a));
        assert_eq!(Loc::parse("relative/path"), None);
        assert_eq!(Loc::parse("/"), Some(Loc::Dir(PathBuf::from("/"))));
    }

    #[test]
    fn trail_survives_going_up() {
        let p = Path::new;
        let deep = p("/home/u/a/b");
        assert_eq!(next_trail(None, None, deep), deep);
        assert_eq!(next_trail(Some(deep), Some(deep), p("/home/u/a")), deep);
        assert_eq!(next_trail(Some(deep), Some(p("/home/u/a")), p("/")), deep);
        // Back down along the trail, to its end.
        assert_eq!(next_trail(Some(deep), Some(p("/home")), deep), deep);
        // A pane that starts deep and goes up first.
        assert_eq!(next_trail(None, Some(deep), p("/home/u")), deep);
    }

    #[test]
    fn trail_restarts_elsewhere() {
        let p = Path::new;
        let trail = Some(p("/home/u/a/b"));
        let from = Some(p("/home/u"));
        assert_eq!(next_trail(trail, from, p("/home/u/c")), p("/home/u/c"));
        // A shared prefix of the name is a different folder.
        assert_eq!(
            next_trail(trail, from, p("/home/u/a/bc")),
            p("/home/u/a/bc")
        );
        // Going deeper extends it.
        assert_eq!(
            next_trail(trail, from, p("/home/u/a/b/c")),
            p("/home/u/a/b/c")
        );
    }

    #[test]
    fn globbing() {
        assert!(glob_match("*.jpg", "photo.jpg"));
        assert!(glob_match("img_??.png", "img_01.png"));
        assert!(!glob_match("*.jpg", "photo.jpeg"));
        assert!(glob_match("*", ""));
    }

    #[test]
    fn globbing_matches_fnmatch_character_classes() {
        // Chromium sends extension filters case-insensitively this way:
        // "*.bin" becomes "*.[bB][iI][nN]".
        assert!(glob_match("*.[bb][ii][nn]", "100mb.bin"));
        assert!(!glob_match("*.[bb][ii][nn]", "notes.txt"));
        assert!(glob_match("*.[a-c]ab", "drum.cab"));
        assert!(!glob_match("*.[a-c]ab", "drum.jar"));
        assert!(glob_match("b[!aeiou]t", "bxt"));
        assert!(!glob_match("b[!aeiou]t", "bat"));
        // A ']' first in the set is a literal member.
        assert!(glob_match("[]]x", "]x"));
        // An unterminated class is a literal '['.
        assert!(glob_match("a[bc", "a[bc"));
        assert!(!glob_match("a[bc", "abc"));
        // Classes combine with the usual wildcards.
        assert!(glob_match("*.[pP][dD][fF]", "doc.PDF"));
        assert!(glob_match("?.[ab]", "1.b"));
    }

    #[test]
    fn directories_remain_visible_under_portal_glob_filter() {
        let filter = crate::portal::filters::Filter::parse(
            r#"{"name":"Binaries","patterns":[["glob","*.bin"]]}"#,
        )
        .unwrap();
        let entry = Entry {
            name: "Telegram Desktop".into(),
            name_lower: "telegram desktop".into(),
            path: "/tmp/Telegram Desktop".into(),
            is_dir: true,
            is_symlink: false,
            is_hidden: false,
            size: 0,
            modified: 0,
            icon: "folder",
            system_icon: "folder",
            category: "folder",
            thumbable: false,
            detail: String::new(),
            display_name: "Telegram Desktop".into(),
        };
        let mime_matches = |_: &str, _: &crate::portal::filters::Filter| false;

        assert!(portal_filter_matches_entry(
            &entry,
            Some(&filter),
            &mime_matches,
        ));
    }

    #[test]
    fn archive_children_lists_one_level() {
        let entries = archive::with_implied_dirs(vec![
            archive::Entry {
                path: "a/b/c.txt".into(),
                is_dir: false,
                size: 3,
                modified: "2024-01-01 00:00:00".into(),
            },
            archive::Entry {
                path: "top.txt".into(),
                is_dir: false,
                size: 1,
                modified: String::new(),
            },
        ]);
        let root = archive_children(Path::new("/x.zip"), "", &entries);
        let mut names: Vec<_> = root.iter().map(|e| e.name.clone()).collect();
        names.sort();
        assert_eq!(names, vec!["a", "top.txt"]);
        let inner = archive_children(Path::new("/x.zip"), "a/b", &entries);
        assert_eq!(inner.len(), 1);
        assert_eq!(inner[0].path, "archive:///x.zip#a/b/c.txt");
    }

    #[test]
    fn changed_selection_ranges_coalesces_only_toggled_rows() {
        let mk = |name: &str| {
            Arc::new(Entry {
                name: name.into(),
                name_lower: name.to_lowercase(),
                path: format!("/tmp/{name}"),
                is_dir: false,
                is_symlink: false,
                is_hidden: false,
                size: 0,
                modified: 0,
                icon: "file",
                system_icon: "text-x-generic",
                category: "other",
                thumbable: false,
                detail: String::new(),
                display_name: name.into(),
            })
        };
        let rows = vec![mk("a"), mk("b"), mk("c"), mk("d"), mk("e")];
        let old = HashSet::from(["/tmp/b".into(), "/tmp/e".into()]);
        let new = HashSet::from(["/tmp/b".into(), "/tmp/c".into(), "/tmp/d".into()]);
        assert_eq!(changed_selection_ranges(&rows, &old, &new), vec![(2, 4)]);
        assert!(changed_selection_ranges(&rows, &new, &new).is_empty());
    }
}
