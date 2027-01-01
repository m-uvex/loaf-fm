//! Lazy, cancellable directory tree model (`DirectoryTreeModel`) embedded in
//! the Extract and Compress dialogs.
//!
//! Only roots (Home, mounted drives, `/`) are populated on open. Expanding a
//! folder lists its immediate subdirectories on a worker thread, guards against
//! symlink cycles via `(dev, ino)`, and cancels stale work on collapse or close.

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
        type DirectoryTreeModel = super::DirectoryTreeRust;
    }

    unsafe extern "RustQt" {
        #[inherit]
        #[cxx_name = "beginResetModel"]
        fn begin_reset_model(self: Pin<&mut DirectoryTreeModel>);
        #[inherit]
        #[cxx_name = "endResetModel"]
        fn end_reset_model(self: Pin<&mut DirectoryTreeModel>);
        #[inherit]
        #[cxx_name = "beginInsertRows"]
        fn begin_insert_rows(
            self: Pin<&mut DirectoryTreeModel>,
            parent: &QModelIndex,
            first: i32,
            last: i32,
        );
        #[inherit]
        #[cxx_name = "endInsertRows"]
        fn end_insert_rows(self: Pin<&mut DirectoryTreeModel>);
        #[inherit]
        #[cxx_name = "beginRemoveRows"]
        fn begin_remove_rows(
            self: Pin<&mut DirectoryTreeModel>,
            parent: &QModelIndex,
            first: i32,
            last: i32,
        );
        #[inherit]
        #[cxx_name = "endRemoveRows"]
        fn end_remove_rows(self: Pin<&mut DirectoryTreeModel>);
        #[inherit]
        fn index(
            self: &DirectoryTreeModel,
            row: i32,
            column: i32,
            parent: &QModelIndex,
        ) -> QModelIndex;

        #[inherit]
        #[qsignal]
        #[cxx_name = "dataChanged"]
        fn data_changed(
            self: Pin<&mut DirectoryTreeModel>,
            top_left: &QModelIndex,
            bottom_right: &QModelIndex,
            roles: &QList_i32,
        );

        #[qinvokable]
        #[cxx_override]
        fn data(self: &DirectoryTreeModel, index: &QModelIndex, role: i32) -> QVariant;
        #[qinvokable]
        #[cxx_override]
        #[cxx_name = "roleNames"]
        fn role_names(self: &DirectoryTreeModel) -> QHash_i32_QByteArray;
        #[qinvokable]
        #[cxx_override]
        #[cxx_name = "rowCount"]
        fn row_count(self: &DirectoryTreeModel, parent: &QModelIndex) -> i32;
    }

    unsafe extern "RustQt" {
        #[qsignal]
        fn folder_chosen(self: Pin<&mut DirectoryTreeModel>, path: QString);
        #[qsignal]
        fn position_requested(self: Pin<&mut DirectoryTreeModel>, row: i32);
    }

    unsafe extern "RustQt" {
        #[qinvokable]
        fn initialize(
            self: Pin<&mut DirectoryTreeModel>,
            home: &QString,
            drives_json: &QString,
            show_hidden: bool,
            include_adb: bool,
        );
        #[qinvokable]
        fn clear(self: Pin<&mut DirectoryTreeModel>);
        #[qinvokable]
        fn select(self: Pin<&mut DirectoryTreeModel>, row: i32);
        #[qinvokable]
        fn toggle(self: Pin<&mut DirectoryTreeModel>, row: i32);
        #[qinvokable]
        fn navigate(self: Pin<&mut DirectoryTreeModel>, row: i32, expand_right: bool);
        #[qinvokable]
        fn reveal(self: Pin<&mut DirectoryTreeModel>, path: &QString);
    }

    impl cxx_qt::Threading for DirectoryTreeModel {}
}

use core::pin::Pin;
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::{
    QByteArray, QHash, QHashPair_i32_QByteArray, QList, QModelIndex, QString, QVariant,
};
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

const ROLE_BASE: i32 = 0x0100;
const ROLE_EXPANDED: i32 = ROLE_BASE + 4;
const ROLE_EXPANDABLE: i32 = ROLE_BASE + 5;
const ROLE_LOADING: i32 = ROLE_BASE + 6;
const ROLE_SELECTED: i32 = ROLE_BASE + 7;
const ROLE_FAILED: i32 = ROLE_BASE + 8;

const ROLES: [&str; 9] = [
    "folderName",
    "folderPath",
    "folderIcon",
    "depth",
    "expanded",
    "expandable",
    "loading",
    "selected",
    "failed",
];

#[derive(Clone, Debug)]
struct TreeRow {
    name: String,
    path: String,
    icon: String,
    depth: i32,
    expanded: bool,
    expandable: bool,
    failed: bool,
    loading_gen: u64,
    cancel: Option<Arc<AtomicBool>>,
}

#[derive(Default)]
pub struct DirectoryTreeRust {
    rows: Vec<TreeRow>,
    selected_path: String,
    reveal_path: String,
    show_hidden: bool,
    next_gen: u64,
}

impl Drop for DirectoryTreeRust {
    fn drop(&mut self) {
        for row in &self.rows {
            if let Some(c) = &row.cancel {
                c.store(true, Ordering::Relaxed);
            }
        }
    }
}

fn clean_abs_path(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let mut out = PathBuf::new();
    for comp in Path::new(trimmed).components() {
        match comp {
            Component::RootDir => out.push("/"),
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(p) => out.push(p),
            Component::Prefix(p) => out.push(p.as_os_str()),
        }
    }
    let s = out.to_string_lossy().to_string();
    if s.is_empty() {
        "/".to_string()
    } else {
        s
    }
}

fn is_path_prefix(parent: &str, child: &str) -> bool {
    if parent == child {
        return true;
    }
    if parent == "/" {
        return child.starts_with('/');
    }
    if parent.ends_with('/') {
        return child.starts_with(parent);
    }
    child
        .strip_prefix(parent)
        .is_some_and(|rest| rest.starts_with('/'))
}

fn build_roots(home: &str, drives_json: &str, include_adb: bool) -> Vec<TreeRow> {
    let mut out = Vec::new();
    let mut push_unique = |name: String, path: String, icon: &str| {
        if out.iter().any(|r: &TreeRow| r.path == path) {
            return;
        }
        out.push(TreeRow {
            name,
            path,
            icon: icon.to_string(),
            depth: 0,
            expanded: false,
            expandable: true,
            failed: false,
            loading_gen: 0,
            cancel: None,
        });
    };

    let clean_home = clean_abs_path(home);
    if clean_home.starts_with('/') && clean_home != "/" {
        push_unique("Home".into(), clean_home, "house");
    }

    if let Ok(arr) = serde_json::from_str::<Vec<serde_json::Value>>(drives_json) {
        for drive in arr {
            let device = drive.get("device").and_then(|v| v.as_str()).unwrap_or("");
            let fs_type = drive.get("fs_type").and_then(|v| v.as_str()).unwrap_or("");
            let is_locked = drive
                .get("is_locked")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            if include_adb && !is_locked && (fs_type == "adb" || crate::adb::is_adb_url(device)) {
                if let Some((_, loc)) = crate::adb::parse_adb_location(device) {
                    let canonical = loc.url();
                    let name = drive
                        .get("name")
                        .and_then(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                        .map(|raw| {
                            serde_json::from_str::<serde_json::Value>(raw)
                                .ok()
                                .and_then(|v| {
                                    v.get("raw").and_then(|r| r.as_str()).map(str::to_string)
                                })
                                .unwrap_or_else(|| raw.to_string())
                        })
                        .unwrap_or_else(|| canonical.clone());
                    push_unique(name, canonical, "android-logo");
                }
                continue;
            }
            let mounted = drive
                .get("mounted")
                .or_else(|| drive.get("is_mounted"))
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            if !mounted {
                continue;
            }
            let mp = drive
                .get("mountpoint")
                .or_else(|| drive.get("mount_point"))
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let clean_mp = clean_abs_path(mp);
            if !clean_mp.starts_with('/') || clean_mp == "/" {
                continue;
            }
            let name = drive
                .get("name")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|raw| {
                    serde_json::from_str::<serde_json::Value>(raw)
                        .ok()
                        .and_then(|v| v.get("raw").and_then(|r| r.as_str()).map(str::to_string))
                        .unwrap_or_else(|| raw.to_string())
                })
                .unwrap_or_else(|| clean_mp.clone());
            push_unique(name, clean_mp, "hard-drive");
        }
    }

    push_unique("File System (/)".into(), "/".into(), "hard-drive");
    out
}

fn ancestor_dev_inos(path: &Path) -> HashSet<(u64, u64)> {
    let mut seen = HashSet::new();
    let mut cur = Some(path);
    while let Some(p) = cur {
        if let Ok(meta) = fs::metadata(p) {
            seen.insert((meta.dev(), meta.ino()));
        }
        cur = p.parent();
    }
    seen
}

fn scan_child_dirs(
    dir: &Path,
    show_hidden: bool,
    ancestors: &HashSet<(u64, u64)>,
    cancelled: &AtomicBool,
) -> Result<Vec<(String, String)>, ()> {
    let entries = fs::read_dir(dir).map_err(|_| ())?;
    let mut dirs = Vec::new();
    for entry in entries.flatten() {
        if cancelled.load(Ordering::Relaxed) {
            return Ok(Vec::new());
        }
        let name = entry.file_name().to_string_lossy().to_string();
        if name.is_empty() || (!show_hidden && name.starts_with('.')) {
            continue;
        }
        let path = entry.path();
        let Ok(meta) = fs::metadata(&path) else {
            continue;
        };
        if !meta.is_dir() {
            continue;
        }
        // Skip symlinks pointing back to an ancestor directory to avoid cycles.
        if entry.file_type().is_ok_and(|ft| ft.is_symlink())
            && ancestors.contains(&(meta.dev(), meta.ino()))
        {
            continue;
        }
        dirs.push((name, path.to_string_lossy().to_string()));
    }
    dirs.sort_by(|a, b| {
        a.0.to_lowercase()
            .cmp(&b.0.to_lowercase())
            .then(a.0.cmp(&b.0))
    });
    Ok(dirs)
}

fn descendant_end(rows: &[TreeRow], row: usize) -> usize {
    let base_depth = rows[row].depth;
    let mut end = row + 1;
    while end < rows.len() && rows[end].depth > base_depth {
        end += 1;
    }
    end
}

fn best_prefix_row(rows: &[TreeRow], target: &str) -> Option<usize> {
    let mut best: Option<(usize, usize)> = None;
    for (idx, row) in rows.iter().enumerate() {
        if is_path_prefix(&row.path, target) {
            let score = row.path.len();
            if best.is_none_or(|(b_score, _)| score > b_score) {
                best = Some((score, idx));
            }
        }
    }
    best.map(|(_, idx)| idx)
}

impl qobject::DirectoryTreeModel {
    pub fn row_count(&self, parent: &QModelIndex) -> i32 {
        if parent.is_valid() {
            0
        } else {
            self.rows.len() as i32
        }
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
        let Some(item) = (row >= 0).then(|| self.rows.get(row as usize)).flatten() else {
            return QVariant::default();
        };
        let s = |v: &str| QVariant::from(&QString::from(v));
        match role - ROLE_BASE {
            0 => s(&item.name),
            1 => s(&item.path),
            2 => s(&item.icon),
            3 => QVariant::from(&item.depth),
            4 => QVariant::from(&item.expanded),
            5 => QVariant::from(&item.expandable),
            6 => QVariant::from(&item.cancel.is_some()),
            7 => QVariant::from(&(item.path == self.selected_path)),
            8 => QVariant::from(&item.failed),
            _ => QVariant::default(),
        }
    }

    fn notify_row(mut self: Pin<&mut Self>, row: usize, role_ids: &[i32]) {
        if row >= self.rows.len() {
            return;
        }
        let root = QModelIndex::default();
        let idx = self.index(row as i32, 0, &root);
        let mut roles = QList::<i32>::default();
        for &r in role_ids {
            roles.append(r);
        }
        self.as_mut().data_changed(&idx, &idx, &roles);
    }

    fn set_selected_path(mut self: Pin<&mut Self>, next: String) {
        let prev = self.selected_path.clone();
        if prev == next {
            return;
        }
        let prev_rows: Vec<usize> = self
            .rows
            .iter()
            .enumerate()
            .filter_map(|(i, r)| (r.path == prev).then_some(i))
            .collect();
        self.as_mut().rust_mut().selected_path = next.clone();
        let next_rows: Vec<usize> = self
            .rows
            .iter()
            .enumerate()
            .filter_map(|(i, r)| (r.path == next).then_some(i))
            .collect();
        for r in prev_rows {
            self.as_mut().notify_row(r, &[ROLE_SELECTED]);
        }
        for r in next_rows {
            self.as_mut().notify_row(r, &[ROLE_SELECTED]);
        }
    }

    pub fn clear(mut self: Pin<&mut Self>) {
        self.as_mut().begin_reset_model();
        {
            let mut rust = self.as_mut().rust_mut();
            for row in &rust.rows {
                if let Some(c) = &row.cancel {
                    c.store(true, Ordering::Relaxed);
                }
            }
            rust.rows.clear();
            rust.selected_path.clear();
            rust.reveal_path.clear();
        }
        self.as_mut().end_reset_model();
    }

    pub fn initialize(
        mut self: Pin<&mut Self>,
        home: &QString,
        drives_json: &QString,
        show_hidden: bool,
        include_adb: bool,
    ) {
        self.as_mut().clear();
        self.as_mut().begin_reset_model();
        {
            let mut rust = self.as_mut().rust_mut();
            rust.show_hidden = show_hidden;
            rust.rows = build_roots(&home.to_string(), &drives_json.to_string(), include_adb);
        }
        self.as_mut().end_reset_model();
    }

    pub fn select(mut self: Pin<&mut Self>, row: i32) {
        let Some(path) = (row >= 0)
            .then(|| self.rows.get(row as usize))
            .flatten()
            .map(|r| r.path.clone())
        else {
            return;
        };
        self.as_mut().rust_mut().reveal_path.clear();
        self.as_mut().set_selected_path(path.clone());
        self.as_mut().folder_chosen(QString::from(&*path));
    }

    fn collapse_row(mut self: Pin<&mut Self>, row: usize) {
        if row >= self.rows.len() {
            return;
        }
        if let Some(c) = self.as_mut().rust_mut().rows[row].cancel.take() {
            c.store(true, Ordering::Relaxed);
        }
        let end = descendant_end(&self.rows, row);
        if end > row + 1 {
            let root = QModelIndex::default();
            self.as_mut()
                .begin_remove_rows(&root, (row + 1) as i32, (end - 1) as i32);
            {
                let mut rust = self.as_mut().rust_mut();
                for child in rust.rows.drain((row + 1)..end) {
                    if let Some(c) = child.cancel {
                        c.store(true, Ordering::Relaxed);
                    }
                }
            }
            self.as_mut().end_remove_rows();
        }
        {
            let r = &mut self.as_mut().rust_mut().rows[row];
            r.expanded = false;
            r.loading_gen = 0;
        }
        self.as_mut()
            .notify_row(row, &[ROLE_EXPANDED, ROLE_LOADING]);
    }

    fn expand_row(mut self: Pin<&mut Self>, row: usize) {
        if row >= self.rows.len() {
            return;
        }
        let (path, expandable, expanded, already_loading) = {
            let r = &self.rows[row];
            (r.path.clone(), r.expandable, r.expanded, r.cancel.is_some())
        };
        if !expandable || expanded || already_loading {
            return;
        }
        let cancel = Arc::new(AtomicBool::new(false));
        let gen = {
            let mut rust = self.as_mut().rust_mut();
            rust.next_gen = rust.next_gen.wrapping_add(1).max(1);
            let g = rust.next_gen;
            rust.rows[row].loading_gen = g;
            rust.rows[row].failed = false;
            rust.rows[row].cancel = Some(Arc::clone(&cancel));
            g
        };
        self.as_mut().notify_row(row, &[ROLE_LOADING, ROLE_FAILED]);

        let show_hidden = self.show_hidden;
        let thread = self.qt_thread();
        let is_adb = crate::adb::is_adb_url(&path);
        let target_path = PathBuf::from(&path);
        std::thread::spawn(move || {
            let result = if is_adb {
                crate::adb::list_subdirs(&path, show_hidden).map_err(|_| ())
            } else {
                let ancestors = ancestor_dev_inos(&target_path);
                scan_child_dirs(&target_path, show_hidden, &ancestors, &cancel)
            };
            if cancel.load(Ordering::Relaxed) {
                return;
            }
            let _ = thread.queue(move |mut model| {
                if cancel.load(Ordering::Relaxed) {
                    return;
                }
                let Some(cur_row) = model
                    .rows
                    .iter()
                    .position(|r| r.path == path && r.loading_gen == gen)
                else {
                    return;
                };
                model.as_mut().rust_mut().rows[cur_row].cancel = None;
                model.as_mut().rust_mut().rows[cur_row].loading_gen = 0;

                match result {
                    Ok(children) => {
                        if children.is_empty() {
                            let r = &mut model.as_mut().rust_mut().rows[cur_row];
                            r.expandable = false;
                            r.expanded = false;
                            r.failed = false;
                            model.as_mut().notify_row(
                                cur_row,
                                &[ROLE_EXPANDED, ROLE_EXPANDABLE, ROLE_LOADING, ROLE_FAILED],
                            );
                        } else {
                            let child_depth = model.rows[cur_row].depth + 1;
                            let new_rows: Vec<TreeRow> = children
                                .into_iter()
                                .map(|(name, child_path)| TreeRow {
                                    name,
                                    path: child_path,
                                    icon: "folder".to_string(),
                                    depth: child_depth,
                                    expanded: false,
                                    expandable: true,
                                    failed: false,
                                    loading_gen: 0,
                                    cancel: None,
                                })
                                .collect();
                            let first = (cur_row + 1) as i32;
                            let last = (cur_row + new_rows.len()) as i32;
                            let root = QModelIndex::default();
                            model.as_mut().begin_insert_rows(&root, first, last);
                            model
                                .as_mut()
                                .rust_mut()
                                .rows
                                .splice((cur_row + 1)..(cur_row + 1), new_rows);
                            model.as_mut().end_insert_rows();
                            {
                                let r = &mut model.as_mut().rust_mut().rows[cur_row];
                                r.expanded = true;
                                r.failed = false;
                            }
                            model
                                .as_mut()
                                .notify_row(cur_row, &[ROLE_EXPANDED, ROLE_LOADING, ROLE_FAILED]);
                        }
                        model.as_mut().continue_reveal();
                    }
                    Err(()) => {
                        let r = &mut model.as_mut().rust_mut().rows[cur_row];
                        r.failed = true;
                        r.expanded = false;
                        model
                            .as_mut()
                            .notify_row(cur_row, &[ROLE_EXPANDED, ROLE_LOADING, ROLE_FAILED]);
                    }
                }
            });
        });
    }

    pub fn toggle(mut self: Pin<&mut Self>, row: i32) {
        if row < 0 || (row as usize) >= self.rows.len() {
            return;
        }
        let idx = row as usize;
        if self.rows[idx].expanded || self.rows[idx].cancel.is_some() {
            self.as_mut().collapse_row(idx);
        } else {
            self.as_mut().expand_row(idx);
        }
    }

    pub fn navigate(mut self: Pin<&mut Self>, row: i32, expand_right: bool) {
        if row < 0 || (row as usize) >= self.rows.len() {
            return;
        }
        let idx = row as usize;
        if expand_right {
            if self.rows[idx].expanded {
                if idx + 1 < self.rows.len() && self.rows[idx + 1].depth > self.rows[idx].depth {
                    self.as_mut().position_requested((idx + 1) as i32);
                }
            } else if self.rows[idx].expandable {
                self.as_mut().expand_row(idx);
            }
        } else if self.rows[idx].expanded {
            self.as_mut().collapse_row(idx);
        } else if self.rows[idx].depth > 0 {
            let parent_depth = self.rows[idx].depth - 1;
            if let Some(parent_row) = (0..idx).rev().find(|&i| self.rows[i].depth == parent_depth) {
                self.as_mut().position_requested(parent_row as i32);
            }
        }
    }

    pub fn reveal(mut self: Pin<&mut Self>, path: &QString) {
        let raw = path.to_string();
        let trimmed = raw.trim();
        let target = if let Some((_, loc)) = crate::adb::parse_adb_location(trimmed) {
            loc.url()
        } else {
            let clean = clean_abs_path(trimmed);
            if !clean.starts_with('/') {
                return;
            }
            clean
        };
        self.as_mut().rust_mut().reveal_path = target;
        self.as_mut().continue_reveal();
    }

    fn continue_reveal(mut self: Pin<&mut Self>) {
        let target = self.reveal_path.clone();
        if target.is_empty() {
            return;
        }
        let Some(best_row) = best_prefix_row(&self.rows, &target) else {
            self.as_mut().rust_mut().reveal_path.clear();
            return;
        };
        if self.rows[best_row].path == target {
            self.as_mut().rust_mut().reveal_path.clear();
            self.as_mut().set_selected_path(target);
            self.as_mut().position_requested(best_row as i32);
            return;
        }
        if !self.rows[best_row].expanded
            && self.rows[best_row].expandable
            && !self.rows[best_row].failed
        {
            self.as_mut().expand_row(best_row);
        } else {
            // Target subfolder is missing (e.g. will be created): select nearest ancestor.
            let nearest = self.rows[best_row].path.clone();
            self.as_mut().rust_mut().reveal_path.clear();
            self.as_mut().set_selected_path(nearest);
            self.as_mut().position_requested(best_row as i32);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_deduplicated_roots_with_home_drives_and_root() {
        let drives = r#"[
            {"name":"Root","mountpoint":"/","mounted":true},
            {"name":"Data","mountpoint":"/mnt/data","mounted":true},
            {"name":"Offline","mountpoint":"/mnt/off","mounted":false},
            {"name":"DupHome","mountpoint":"/home/alice","mounted":true}
        ]"#;
        let roots = build_roots("/home/alice", drives, false);
        let paths: Vec<&str> = roots.iter().map(|r| r.path.as_str()).collect();
        assert_eq!(paths, vec!["/home/alice", "/mnt/data", "/"]);
        assert_eq!(roots[0].icon, "house");
        assert_eq!(roots[1].name, "Data");
        assert_eq!(roots[2].path, "/");
    }

    #[test]
    fn includes_adb_roots_when_enabled_and_matches_adb_prefixes() {
        let phone = crate::adb::root("PIXEL7").unwrap();
        let dcim = phone
            .child(crate::adb::INTERNAL)
            .unwrap()
            .child("DCIM")
            .unwrap();
        let drives = serde_json::json!([
            {
                "name": r#"{"raw":"Pixel 7"}"#,
                "device": phone.url(),
                "provider": "mtp",
                "fs_type": "adb",
                "is_mounted": false,
                "is_locked": false
            }
        ])
        .to_string();
        let without = build_roots("/home/alice", &drives, false);
        assert_eq!(without.len(), 2);

        let with = build_roots("/home/alice", &drives, true);
        assert_eq!(with.len(), 3);
        assert_eq!(with[1].name, "Pixel 7");
        assert_eq!(with[1].path, phone.url());
        assert_eq!(with[1].icon, "android-logo");
        assert_eq!(best_prefix_row(&with, &dcim.url()), Some(1));
        assert_eq!(best_prefix_row(&with, "/etc"), Some(2));
    }

    #[test]
    fn scan_skips_hidden_and_symlink_cycles() {
        let root = std::env::temp_dir().join(format!("loaf-dirtree-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("Beta")).unwrap();
        fs::create_dir_all(root.join("alpha")).unwrap();
        fs::create_dir_all(root.join(".secret")).unwrap();
        fs::write(root.join("file.txt"), b"x").unwrap();
        std::os::unix::fs::symlink(&root, root.join("loop")).unwrap();

        let ancestors = ancestor_dev_inos(&root);
        let cancel = AtomicBool::new(false);
        let visible = scan_child_dirs(&root, false, &ancestors, &cancel).unwrap();
        let names: Vec<&str> = visible.iter().map(|(n, _)| n.as_str()).collect();
        assert_eq!(names, vec!["alpha", "Beta"]);

        let all = scan_child_dirs(&root, true, &ancestors, &cancel).unwrap();
        let all_names: Vec<&str> = all.iter().map(|(n, _)| n.as_str()).collect();
        assert_eq!(all_names, vec![".secret", "alpha", "Beta"]);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn best_prefix_picks_deepest_matching_ancestor() {
        let rows = build_roots(
            "/home/alice",
            r#"[{"name":"Data","mountpoint":"/mnt/data","mounted":true}]"#,
            false,
        );
        assert_eq!(best_prefix_row(&rows, "/home/alice/Docs"), Some(0));
        assert_eq!(best_prefix_row(&rows, "/mnt/data/archive"), Some(1));
        assert_eq!(best_prefix_row(&rows, "/home/alice2"), Some(2));
        assert_eq!(best_prefix_row(&rows, "/etc"), Some(2));
    }
}
