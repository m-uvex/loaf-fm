//! On-demand single-filesystem disk usage scanner and in-memory tree view.
//!
//! Scans allocated file blocks (`blocks * 512`) while deduplicating hard links
//! per `(dev, ino)` and avoiding symlinks and cross-filesystem mount points.

use crate::util;
use serde::Serialize;
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const MAX_RING_DEPTH: usize = 3;
const MAX_RING_SEGMENTS: usize = 96;
const MAX_CHILDREN_PER_RING: usize = 24;
const MIN_ARC_FRACTION: f64 = 0.012;
const MAX_LIST_ENTRIES: usize = 500;

/// Checks whether `path` is a supported local directory for disk usage analysis.
fn validate_target(path: &Path) -> Result<PathBuf, &'static str> {
    if path.as_os_str().is_empty() || !path.is_absolute() {
        return Err("Only local folders can be analyzed");
    }
    if crate::network::is_remote_path(path) {
        return Err("Remote folders are not supported yet");
    }
    let meta = fs::symlink_metadata(path).map_err(|_| "Folder is unavailable")?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return Err("Only real local folders can be analyzed");
    }
    let path = fs::canonicalize(path).map_err(|_| "Folder is unavailable")?;
    if crate::network::is_remote_path(&path) {
        return Err("Remote or FUSE folders are not supported yet");
    }
    if let Some((_, fs_type, _)) = crate::info::mount_of(&path) {
        if crate::trash::is_virtual_fs(&fs_type) && fs_type != "tmpfs" && fs_type != "overlay" {
            return Err("Virtual filesystems are not supported");
        }
    }
    Ok(path)
}

pub fn is_supported_target(path: &Path) -> bool {
    path.is_absolute() && !crate::network::is_remote_path(path)
}

#[derive(Clone, Debug)]
pub struct DiskNode {
    pub id: usize,
    pub parent: Option<usize>,
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub allocated_bytes: u64,
    pub logical_bytes: u64,
    pub file_count: u64,
    pub dir_count: u64,
    pub children: Vec<usize>,
    pub has_error: bool,
}

#[derive(Clone, Debug)]
pub struct DiskScanTree {
    pub root_path: String,
    pub mount_point: String,
    pub fs_type: String,
    pub fs_total_bytes: u64,
    pub fs_free_bytes: u64,
    pub status: &'static str,
    pub error_count: u64,
    pub error_message: String,
    pub nodes: Vec<DiskNode>,
}

#[derive(Clone, Debug, Serialize)]
pub struct CrumbItem {
    pub node_id: usize,
    pub name: String,
    pub path: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct EntryItem {
    pub node_id: i64,
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub is_summary: bool,
    pub allocated_bytes: u64,
    pub allocated_str: String,
    pub logical_bytes: u64,
    pub logical_str: String,
    pub share_percent: f64,
    pub file_count: u64,
    pub dir_count: u64,
    pub has_error: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct RingSegment {
    pub node_id: i64,
    pub parent_id: usize,
    pub depth: usize,
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub allocated_bytes: u64,
    pub allocated_str: String,
    pub share_percent: f64,
    pub start_frac: f64,
    pub end_frac: f64,
    pub color_slot: usize,
}

fn display_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| path.to_string_lossy().into_owned())
}

impl DiskScanTree {
    pub fn failed(root: &Path, message: impl Into<String>) -> Self {
        let root_str = root.to_string_lossy().into_owned();
        Self {
            root_path: root_str.clone(),
            mount_point: String::new(),
            fs_type: String::new(),
            fs_total_bytes: 0,
            fs_free_bytes: 0,
            status: "failed",
            error_count: 1,
            error_message: message.into(),
            nodes: vec![DiskNode {
                id: 0,
                parent: None,
                name: display_name(root),
                path: root_str,
                is_dir: true,
                allocated_bytes: 0,
                logical_bytes: 0,
                file_count: 0,
                dir_count: 0,
                children: Vec::new(),
                has_error: true,
            }],
        }
    }

    pub fn focus_json(&self, scan_id: u64, requested_id: usize) -> serde_json::Value {
        if self.nodes.is_empty() {
            return serde_json::json!({ "valid": false });
        }
        let node_id = if requested_id < self.nodes.len() && self.nodes[requested_id].is_dir {
            requested_id
        } else {
            0
        };
        let node = &self.nodes[node_id];

        let mut breadcrumbs = Vec::new();
        let mut cursor = Some(node_id);
        while let Some(id) = cursor {
            let cur = &self.nodes[id];
            breadcrumbs.push(CrumbItem {
                node_id: cur.id,
                name: cur.name.clone(),
                path: cur.path.clone(),
            });
            cursor = cur.parent;
        }
        breadcrumbs.reverse();

        let total_alloc = node.allocated_bytes;
        let entries = self.build_entries(node, total_alloc);
        let rings = self.build_rings(node);

        serde_json::json!({
            "valid": true,
            "scan_id": scan_id,
            "node_id": node.id,
            "root_path": self.root_path,
            "focus_path": node.path,
            "focus_name": node.name,
            "allocated_bytes": node.allocated_bytes,
            "allocated_str": util::format_size(node.allocated_bytes),
            "logical_bytes": node.logical_bytes,
            "logical_str": util::format_size(node.logical_bytes),
            "file_count": node.file_count,
            "dir_count": node.dir_count,
            "status": self.status,
            "error_count": self.error_count,
            "error_message": self.error_message,
            "mount_point": self.mount_point,
            "fs_type": self.fs_type,
            "fs_total_bytes": self.fs_total_bytes,
            "fs_free_bytes": self.fs_free_bytes,
            "fs_total_str": if self.fs_total_bytes > 0 { util::format_size(self.fs_total_bytes) } else { String::new() },
            "fs_free_str": if self.fs_total_bytes > 0 { util::format_size(self.fs_free_bytes) } else { String::new() },
            "breadcrumbs": breadcrumbs,
            "entries": entries,
            "rings": rings,
        })
    }

    fn build_entries(&self, focus: &DiskNode, total_alloc: u64) -> Vec<EntryItem> {
        let mut entries = Vec::with_capacity(focus.children.len().min(MAX_LIST_ENTRIES + 1));
        let mut omitted_files = 0u64;
        let mut omitted_alloc = 0u64;
        let mut omitted_logical = 0u64;

        for &child_id in &focus.children {
            let child = &self.nodes[child_id];
            // Keep all folders accessible in the list even when file count is huge.
            if !child.is_dir && entries.len() >= MAX_LIST_ENTRIES {
                omitted_files += 1;
                omitted_alloc = omitted_alloc.saturating_add(child.allocated_bytes);
                omitted_logical = omitted_logical.saturating_add(child.logical_bytes);
                continue;
            }
            let pct = if total_alloc > 0 {
                (child.allocated_bytes as f64 / total_alloc as f64) * 100.0
            } else {
                0.0
            };
            entries.push(EntryItem {
                node_id: child.id as i64,
                name: child.name.clone(),
                path: child.path.clone(),
                is_dir: child.is_dir,
                is_summary: false,
                allocated_bytes: child.allocated_bytes,
                allocated_str: util::format_size(child.allocated_bytes),
                logical_bytes: child.logical_bytes,
                logical_str: util::format_size(child.logical_bytes),
                share_percent: pct,
                file_count: child.file_count,
                dir_count: child.dir_count,
                has_error: child.has_error,
            });
        }

        if omitted_files > 0 {
            let pct = if total_alloc > 0 {
                (omitted_alloc as f64 / total_alloc as f64) * 100.0
            } else {
                0.0
            };
            entries.push(EntryItem {
                node_id: -1,
                name: format!("{} more small files", omitted_files),
                path: String::new(),
                is_dir: false,
                is_summary: true,
                allocated_bytes: omitted_alloc,
                allocated_str: util::format_size(omitted_alloc),
                logical_bytes: omitted_logical,
                logical_str: util::format_size(omitted_logical),
                share_percent: pct,
                file_count: omitted_files,
                dir_count: 0,
                has_error: false,
            });
        }

        entries
    }

    fn build_rings(&self, focus: &DiskNode) -> Vec<RingSegment> {
        let mut segments = Vec::new();
        if focus.allocated_bytes == 0 {
            return segments;
        }
        self.push_ring_children(
            focus.id,
            focus.allocated_bytes,
            0,
            0.0,
            1.0,
            None,
            &mut segments,
        );
        segments
    }

    #[allow(clippy::too_many_arguments)]
    fn push_ring_children(
        &self,
        parent_id: usize,
        root_total: u64,
        depth: usize,
        span_start: f64,
        span_end: f64,
        inherited_slot: Option<usize>,
        out: &mut Vec<RingSegment>,
    ) {
        if depth >= MAX_RING_DEPTH || out.len() >= MAX_RING_SEGMENTS {
            return;
        }
        let parent = &self.nodes[parent_id];
        if parent.allocated_bytes == 0 || span_end <= span_start {
            return;
        }

        let span = span_end - span_start;
        let mut cursor = span_start;
        let mut other_bytes = 0u64;
        let mut emitted_in_ring = 0usize;

        for (idx, &child_id) in parent.children.iter().enumerate() {
            let child = &self.nodes[child_id];
            if child.allocated_bytes == 0 {
                continue;
            }
            let frac = span * (child.allocated_bytes as f64 / parent.allocated_bytes as f64);
            if out.len() >= MAX_RING_SEGMENTS
                || emitted_in_ring >= MAX_CHILDREN_PER_RING
                || frac < MIN_ARC_FRACTION
            {
                other_bytes = other_bytes.saturating_add(child.allocated_bytes);
                continue;
            }

            let seg_end = (cursor + frac).min(span_end);
            let slot = inherited_slot.unwrap_or(idx);
            let share_percent = (child.allocated_bytes as f64 / root_total as f64) * 100.0;
            out.push(RingSegment {
                node_id: child.id as i64,
                parent_id,
                depth,
                name: child.name.clone(),
                path: child.path.clone(),
                is_dir: child.is_dir,
                allocated_bytes: child.allocated_bytes,
                allocated_str: util::format_size(child.allocated_bytes),
                share_percent,
                start_frac: cursor,
                end_frac: seg_end,
                color_slot: slot,
            });
            emitted_in_ring += 1;

            if child.is_dir && depth + 1 < MAX_RING_DEPTH {
                self.push_ring_children(
                    child.id,
                    root_total,
                    depth + 1,
                    cursor,
                    seg_end,
                    Some(slot),
                    out,
                );
            }
            cursor = seg_end;
        }

        if other_bytes > 0 && out.len() < MAX_RING_SEGMENTS {
            let frac = span_end - cursor;
            if frac >= MIN_ARC_FRACTION {
                out.push(RingSegment {
                    node_id: -1,
                    parent_id,
                    depth,
                    name: "Other".to_string(),
                    path: String::new(),
                    is_dir: false,
                    allocated_bytes: other_bytes,
                    allocated_str: util::format_size(other_bytes),
                    share_percent: (other_bytes as f64 / root_total as f64) * 100.0,
                    start_frac: cursor,
                    end_frac: span_end,
                    color_slot: usize::MAX,
                });
            }
        }
    }
}

/// Scans `root` on the current thread until finished or `cancelled()` turns true.
/// Returns `None` if cancelled before completion.
pub fn scan_tree(
    root: &Path,
    cancelled: &dyn Fn() -> bool,
    progress: &mut dyn FnMut(u64, u64, u64, &Path),
) -> Option<DiskScanTree> {
    if cancelled() {
        return None;
    }
    let root = match validate_target(root) {
        Ok(p) => p,
        Err(msg) => return Some(DiskScanTree::failed(root, msg)),
    };
    let root_meta = match fs::symlink_metadata(&root) {
        Ok(m) => m,
        Err(err) => return Some(DiskScanTree::failed(&root, err.to_string())),
    };
    let root_dev = root_meta.dev();
    let root_read = match fs::read_dir(&root) {
        Ok(rd) => rd,
        Err(err) => return Some(DiskScanTree::failed(&root, err.to_string())),
    };

    let root_str = root.to_string_lossy().into_owned();
    let mount = crate::info::mount_of(&root);
    let usage = crate::drives::statvfs(&root_str);
    let mounts = fs::read_to_string("/proc/self/mounts").unwrap_or_default();
    let nested_mounts = nested_mount_points(&root, &mounts);

    let mut nodes = vec![DiskNode {
        id: 0,
        parent: None,
        name: display_name(&root),
        path: root_str.clone(),
        is_dir: true,
        allocated_bytes: 0,
        logical_bytes: 0,
        file_count: 0,
        dir_count: 0,
        children: Vec::new(),
        has_error: false,
    }];

    let mut seen_inodes: HashSet<(u64, u64)> = HashSet::new();
    let mut stack: Vec<(usize, PathBuf, Option<fs::ReadDir>)> =
        vec![(0, root.clone(), Some(root_read))];
    let mut error_count = 0u64;
    let mut scanned_items = 0u64;
    let mut total_alloc = 0u64;
    let mut total_logical = 0u64;
    let mut last_emit = Instant::now();

    while let Some((parent_id, dir_path, preopened_rd)) = stack.pop() {
        if cancelled() {
            return None;
        }
        let rd = match preopened_rd {
            Some(rd) => rd,
            None => match fs::read_dir(&dir_path) {
                Ok(rd) => rd,
                Err(_) => {
                    nodes[parent_id].has_error = true;
                    error_count += 1;
                    continue;
                }
            },
        };

        for entry in rd {
            if cancelled() {
                return None;
            }
            let entry = match entry {
                Ok(e) => e,
                Err(_) => {
                    nodes[parent_id].has_error = true;
                    error_count += 1;
                    continue;
                }
            };
            let entry_path = entry.path();
            if nested_mounts.contains(&entry_path) {
                continue;
            }
            let meta = match fs::symlink_metadata(&entry_path) {
                Ok(m) => m,
                Err(_) => {
                    nodes[parent_id].has_error = true;
                    error_count += 1;
                    continue;
                }
            };
            // Never follow symlinks or cross into a different mounted filesystem.
            if meta.file_type().is_symlink() {
                continue;
            }
            if meta.dev() != root_dev {
                continue;
            }

            let is_dir = meta.is_dir();
            let (alloc, logical) = if meta.is_file() {
                let unique = meta.nlink() <= 1 || seen_inodes.insert((meta.dev(), meta.ino()));
                if unique {
                    (meta.blocks().saturating_mul(512), meta.len())
                } else {
                    (0, 0)
                }
            } else {
                (0, 0)
            };

            let id = nodes.len();
            nodes.push(DiskNode {
                id,
                parent: Some(parent_id),
                name: entry.file_name().to_string_lossy().into_owned(),
                path: entry_path.to_string_lossy().into_owned(),
                is_dir,
                allocated_bytes: alloc,
                logical_bytes: logical,
                file_count: u64::from(meta.is_file()),
                dir_count: u64::from(is_dir),
                children: Vec::new(),
                has_error: false,
            });
            nodes[parent_id].children.push(id);

            if is_dir {
                stack.push((id, entry_path.clone(), None));
            }

            scanned_items += 1;
            total_alloc = total_alloc.saturating_add(alloc);
            total_logical = total_logical.saturating_add(logical);
            if scanned_items.is_multiple_of(256) && last_emit.elapsed() >= Duration::from_millis(80)
            {
                progress(scanned_items, total_alloc, total_logical, &entry_path);
                last_emit = Instant::now();
            }
        }
    }

    if cancelled() {
        return None;
    }

    // Because children are always pushed after their parent, parent_id < child_id holds
    // across the entire arena, so one reverse pass aggregates bottom-up without recursion.
    for id in (1..nodes.len()).rev() {
        if cancelled() {
            return None;
        }
        let Some(parent_id) = nodes[id].parent else {
            continue;
        };
        let alloc = nodes[id].allocated_bytes;
        let logical = nodes[id].logical_bytes;
        let files = nodes[id].file_count;
        let dirs = nodes[id].dir_count;
        let child_err = nodes[id].has_error;
        nodes[parent_id].allocated_bytes = nodes[parent_id].allocated_bytes.saturating_add(alloc);
        nodes[parent_id].logical_bytes = nodes[parent_id].logical_bytes.saturating_add(logical);
        nodes[parent_id].file_count = nodes[parent_id].file_count.saturating_add(files);
        nodes[parent_id].dir_count = nodes[parent_id].dir_count.saturating_add(dirs);
        if child_err {
            nodes[parent_id].has_error = true;
        }
    }

    // Sort children by allocated size descending, then logical size, dirs first, name ascending.
    for idx in 0..nodes.len() {
        if cancelled() {
            return None;
        }
        let mut children = std::mem::take(&mut nodes[idx].children);
        children.sort_by(|&a, &b| {
            let na = &nodes[a];
            let nb = &nodes[b];
            nb.allocated_bytes
                .cmp(&na.allocated_bytes)
                .then_with(|| nb.logical_bytes.cmp(&na.logical_bytes))
                .then_with(|| nb.is_dir.cmp(&na.is_dir))
                .then_with(|| na.name.to_lowercase().cmp(&nb.name.to_lowercase()))
        });
        nodes[idx].children = children;
    }

    Some(DiskScanTree {
        root_path: root_str,
        mount_point: mount.as_ref().map(|m| m.0.clone()).unwrap_or_default(),
        fs_type: mount.as_ref().map(|m| m.1.clone()).unwrap_or_default(),
        fs_total_bytes: usage.map(|(t, _)| t).unwrap_or(0),
        fs_free_bytes: usage.map(|(_, f)| f).unwrap_or(0),
        status: if error_count > 0 {
            "partial"
        } else {
            "complete"
        },
        error_count,
        error_message: if error_count > 0 {
            format!("{error_count} unreadable item(s) skipped")
        } else {
            String::new()
        },
        nodes,
    })
}

fn nested_mount_points(root: &Path, mounts: &str) -> HashSet<PathBuf> {
    mounts
        .lines()
        .filter_map(|line| line.split_whitespace().nth(1))
        .map(|point| PathBuf::from(crate::trash::unescape_mount(point)))
        .filter(|point| point != root && point.starts_with(root))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Seek, SeekFrom, Write};
    use std::os::unix::fs::{symlink, PermissionsExt};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    struct TempDir(PathBuf);

    #[test]
    fn nested_mounts_include_bind_mounts_and_decode_paths() {
        let mounts = r"/dev/root /mnt ext4 rw 0 0
/dev/root /mnt/Bind\040mount ext4 rw 0 0
/dev/data /mnt/data ext4 rw 0 0
/dev/other /mnt-other ext4 rw 0 0";
        assert_eq!(
            nested_mount_points(Path::new("/mnt"), mounts),
            HashSet::from([PathBuf::from("/mnt/Bind mount"), PathBuf::from("/mnt/data")])
        );
    }
    impl TempDir {
        fn new(tag: &str) -> Self {
            let n = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let p = std::env::temp_dir().join(format!("loaf_disk_usage_{tag}_{n}"));
            fs::create_dir_all(&p).unwrap();
            Self(p)
        }
        fn path(&self) -> &Path {
            &self.0
        }
    }
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn expected_blocks_bytes(path: &Path) -> u64 {
        fs::symlink_metadata(path)
            .map(|m| m.blocks().saturating_mul(512))
            .unwrap_or(0)
    }

    #[test]
    fn scans_nested_hidden_hardlinks_symlinks_and_sparse_allocated_bytes() {
        let tmp = TempDir::new("nested");
        let root = tmp.path();
        let sub = root.join("sub");
        let empty = root.join("empty");
        let deep = sub.join("deep");
        fs::create_dir_all(&deep).unwrap();
        fs::create_dir_all(&empty).unwrap();

        let alpha = root.join("alpha.bin");
        fs::write(&alpha, vec![b'a'; 8192]).unwrap();
        let hidden = root.join(".hidden");
        fs::write(&hidden, vec![b'h'; 4096]).unwrap();

        // Hard link inside sub should be counted only once per scan.
        let hard = sub.join("alpha-hardlink.bin");
        fs::hard_link(&alpha, &hard).unwrap();

        // Sparse file: logical length 1 MiB, allocated blocks << logical.
        let sparse = deep.join("sparse.bin");
        {
            let mut f = fs::File::create(&sparse).unwrap();
            f.seek(SeekFrom::Start(1024 * 1024 - 1)).unwrap();
            f.write_all(&[1]).unwrap();
        }

        // Symlink loop and external symlink must never be followed.
        symlink(root, deep.join("loop")).unwrap();
        let outside = tmp.path().with_file_name("nonexistent-outside-target");
        symlink(&outside, sub.join("dangling")).unwrap();

        let tree = scan_tree(root, &|| false, &mut |_, _, _, _| {}).unwrap();
        assert_eq!(tree.status, "complete");

        let expected_alloc = expected_blocks_bytes(&alpha)
            + expected_blocks_bytes(&hidden)
            + expected_blocks_bytes(&sparse);
        let expected_logical = 8192 + 4096 + (1024 * 1024);

        let root_focus = tree.focus_json(1, 0);
        assert_eq!(root_focus["allocated_bytes"].as_u64(), Some(expected_alloc));
        assert_eq!(root_focus["logical_bytes"].as_u64(), Some(expected_logical));
        assert!(expected_alloc < expected_logical);

        // Empty folder is preserved in entries even though it has 0 bytes and no chart arc.
        let entries = root_focus["entries"].as_array().unwrap();
        assert!(entries
            .iter()
            .any(|e| e["name"] == "empty" && e["is_dir"] == true && e["allocated_bytes"] == 0));
        assert!(entries.iter().any(|e| e["name"] == ".hidden"));

        // Focus sub -> verify breadcrumbs & child focus without rescanning.
        let sub_id = entries.iter().find(|e| e["name"] == "sub").unwrap()["node_id"]
            .as_u64()
            .unwrap() as usize;
        let sub_focus = tree.focus_json(1, sub_id);
        let crumbs = sub_focus["breadcrumbs"].as_array().unwrap();
        assert_eq!(crumbs.len(), 2);
        assert_eq!(crumbs[0]["node_id"], 0);
        assert_eq!(crumbs[1]["node_id"], sub_id);
    }

    #[test]
    fn cancellation_stops_scan_and_returns_none() {
        let tmp = TempDir::new("cancel");
        for i in 0..20 {
            let d = tmp.path().join(format!("d{i}"));
            fs::create_dir(&d).unwrap();
            fs::write(d.join("f"), b"hello").unwrap();
        }
        let cancelled = AtomicBool::new(true);
        let res = scan_tree(
            tmp.path(),
            &|| cancelled.load(Ordering::Relaxed),
            &mut |_, _, _, _| {},
        );
        assert!(res.is_none());
    }

    #[test]
    fn unreadable_subdir_yields_partial_and_unreadable_root_fails() {
        let tmp = TempDir::new("perms");
        let root = tmp.path().join("root");
        let locked = root.join("locked");
        let ok = root.join("ok");
        fs::create_dir_all(&locked).unwrap();
        fs::create_dir_all(&ok).unwrap();
        fs::write(locked.join("secret"), vec![b'x'; 4096]).unwrap();
        fs::write(ok.join("visible"), vec![b'v'; 4096]).unwrap();

        fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();
        let is_root_user = unsafe { libc::geteuid() == 0 };
        let tree = scan_tree(&root, &|| false, &mut |_, _, _, _| {}).unwrap();
        if !is_root_user {
            assert_eq!(tree.status, "partial");
            assert!(tree.error_count >= 1);
            assert!(tree.nodes[0].has_error);
        }
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();

        fs::set_permissions(&root, fs::Permissions::from_mode(0o000)).unwrap();
        let failed = scan_tree(&root, &|| false, &mut |_, _, _, _| {}).unwrap();
        if !is_root_user {
            assert_eq!(failed.status, "failed");
        }
        fs::set_permissions(&root, fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[test]
    fn rings_are_bounded_and_validation_rejects_files_and_symlinks() {
        let tmp = TempDir::new("bounds");
        let file = tmp.path().join("file.txt");
        fs::write(&file, b"abc").unwrap();
        assert!(validate_target(&file).is_err());

        let link = tmp.path().join("dir-link");
        symlink(tmp.path(), &link).unwrap();
        assert!(validate_target(&link).is_err());

        let wide = tmp.path().join("wide");
        fs::create_dir(&wide).unwrap();
        for i in 0..80 {
            let d = wide.join(format!("dir-{i:03}"));
            fs::create_dir(&d).unwrap();
            fs::write(d.join("data"), vec![b'z'; 4096]).unwrap();
        }
        let tree = scan_tree(&wide, &|| false, &mut |_, _, _, _| {}).unwrap();
        let focus = tree.focus_json(42, 0);
        let rings = focus["rings"].as_array().unwrap();
        assert!(rings.len() <= MAX_RING_SEGMENTS);
        let entries = focus["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 80);
    }
}
