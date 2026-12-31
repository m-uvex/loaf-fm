//! Disk image loop-device mounting and detachment via UDisks2.

use crate::drives::{self, Drive};
use crate::listing;
use std::fs;
use std::path::Path;
use std::thread;
use std::time::Duration;

const LOOP_PROBE_ATTEMPTS: usize = 10;
const LOOP_PROBE_DELAY: Duration = Duration::from_millis(150);

const DISK_IMAGE_EXTS: &[&str] = &[
    "btrfs", "dmg", "erofs", "exfat", "ext2", "ext3", "ext4", "fat", "img", "iso", "ntfs", "raw",
    "sfs", "squashfs", "udf", "vfat", "xfs",
];

pub fn is_disk_image_path(path: &str) -> bool {
    if path.is_empty() {
        return false;
    }
    let Some(name) = Path::new(path).file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    let ext = listing::extension(name);
    !ext.is_empty() && DISK_IMAGE_EXTS.binary_search(&ext.as_str()).is_ok()
}

/// Disk images that mount directly on open (ISOs stay browsable as archives
/// unless explicitly mounted from the context menu).
pub fn is_direct_mount_image_path(path: &str) -> bool {
    if !is_disk_image_path(path) {
        return false;
    }
    let Some(name) = Path::new(path).file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    listing::extension(name) != "iso"
}

pub fn is_system_path(path: &str) -> bool {
    path == "/snap"
        || path.starts_with("/snap/")
        || path.starts_with("/var/lib/snapd/")
        || path == "/nix/store"
        || path.starts_with("/nix/store/")
        || path == "/boot"
        || path.starts_with("/boot/")
}

pub fn backing_file_for_loop(loop_name: &str) -> Option<String> {
    if !loop_name.starts_with("loop") {
        return None;
    }
    let raw = fs::read_to_string(format!("/sys/block/{loop_name}/loop/backing_file")).ok()?;
    let trimmed = raw.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

pub fn is_likely_esp(label: &str, fs_type: &str, size_bytes: u64) -> bool {
    let lower = label.to_ascii_lowercase();
    if matches!(lower.as_str(), "efi" | "esp" | "boot" | "bootfs") {
        return true;
    }
    matches!(fs_type, "vfat" | "fat") && size_bytes > 0 && size_bytes <= 512 * 1024 * 1024
}

fn raw_display_label(name: &str) -> String {
    serde_json::from_str::<serde_json::Value>(name)
        .ok()
        .and_then(|v| v.get("raw").and_then(|r| r.as_str()).map(str::to_string))
        .unwrap_or_else(|| name.to_string())
}

/// Orders loop partitions so the main filesystem mounts and opens before a
/// small EFI System Partition or boot partition.
pub fn order_loop_partitions(mut parts: Vec<Drive>) -> Vec<Drive> {
    parts.sort_by(|a, b| {
        let a_esp = is_likely_esp(&raw_display_label(&a.name), &a.fs_type, a.total_bytes);
        let b_esp = is_likely_esp(&raw_display_label(&b.name), &b.fs_type, b.total_bytes);
        a_esp
            .cmp(&b_esp)
            .then_with(|| b.total_bytes.cmp(&a.total_bytes))
            .then_with(|| a.device.cmp(&b.device))
    });
    parts
}

fn canonical_string(path: &str) -> String {
    fs::canonicalize(path)
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_else(|_| path.to_string())
}

fn existing_loop_for_image(image_path: &str) -> Option<String> {
    let wanted = canonical_string(image_path);
    let entries = fs::read_dir("/sys/block").ok()?;
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if let Some(backing) = backing_file_for_loop(&name) {
            if canonical_string(&backing) == wanted {
                return Some(format!("/dev/{name}"));
            }
        }
    }
    None
}

fn parse_loop_setup_reply(json: &str) -> Result<(String, String), String> {
    let v: serde_json::Value =
        serde_json::from_str(json).map_err(|e| format!("Invalid UDisks2 reply: {e}"))?;
    if v.get("ok").and_then(|x| x.as_bool()) != Some(true) {
        return Err(v
            .get("error")
            .and_then(|x| x.as_str())
            .unwrap_or("Could not set up loop device")
            .to_string());
    }
    let obj = v
        .get("object")
        .and_then(|x| x.as_str())
        .unwrap_or_default()
        .to_string();
    let dev = v
        .get("device")
        .and_then(|x| x.as_str())
        .unwrap_or_default()
        .to_string();
    if obj.is_empty() || dev.is_empty() {
        return Err("UDisks2 returned an incomplete loop device".to_string());
    }
    Ok((obj, dev))
}

fn delete_loop_device(loop_dev: &str) -> Result<(), String> {
    let reply = crate::native::ffi::udisks_loop_delete_json(loop_dev);
    let v: serde_json::Value =
        serde_json::from_str(&reply).map_err(|e| format!("Invalid UDisks2 reply: {e}"))?;
    if v.get("ok").and_then(|x| x.as_bool()) == Some(true) {
        Ok(())
    } else {
        Err(v
            .get("error")
            .and_then(|x| x.as_str())
            .unwrap_or("Could not detach disk image")
            .to_string())
    }
}

/// Attaches `image_path` as a read-only UDisks2 loop device and mounts its
/// primary filesystem partition, returning the mount point.
pub fn mount_image(image_path: &str) -> Result<String, String> {
    let path = Path::new(image_path);
    if !path.is_file() {
        return Err("Disk image not found".to_string());
    }

    let (loop_dev, created_new) = if let Some(existing) = existing_loop_for_image(image_path) {
        (existing, false)
    } else {
        let reply = crate::native::ffi::udisks_loop_setup_json(image_path, true);
        let (_, dev) = parse_loop_setup_reply(&reply)?;
        (dev, true)
    };

    let mut found_parts = Vec::new();
    for attempt in 0..LOOP_PROBE_ATTEMPTS {
        let blocks: Vec<Drive> = drives::list_block()
            .into_iter()
            .filter(|d| d.disk == loop_dev || d.device == loop_dev)
            .collect();
        if !blocks.is_empty() {
            found_parts = order_loop_partitions(blocks);
            break;
        }
        if attempt + 1 < LOOP_PROBE_ATTEMPTS {
            thread::sleep(LOOP_PROBE_DELAY);
        }
    }

    if found_parts.is_empty() {
        if created_new {
            let _ = delete_loop_device(&loop_dev);
        }
        return Err("No mountable filesystem found in disk image".to_string());
    }

    let mut primary_mount = String::new();
    let mut first_err: Option<String> = None;
    for part in found_parts {
        if part.is_mounted && !part.mount_point.is_empty() {
            if primary_mount.is_empty() {
                primary_mount = part.mount_point;
            }
            continue;
        }
        match drives::mount(&part.device) {
            Ok(mp) => {
                if primary_mount.is_empty() {
                    primary_mount = mp;
                }
            }
            Err(e) => {
                if primary_mount.is_empty() && first_err.is_none() {
                    first_err = Some(e);
                }
            }
        }
    }

    if !primary_mount.is_empty() {
        Ok(primary_mount)
    } else {
        if created_new {
            let _ = delete_loop_device(&loop_dev);
        }
        Err(first_err.unwrap_or_else(|| "Could not mount disk image".to_string()))
    }
}

/// Unmounts every partition on `loop_disk` and deletes the loop device.
pub fn detach_image(loop_disk: &str, current_drives: &[Drive]) -> Result<(), String> {
    for d in current_drives
        .iter()
        .filter(|d| d.disk == loop_disk && d.is_mounted)
    {
        drives::unmount(&d.device)?;
    }
    for d in current_drives
        .iter()
        .filter(|d| d.disk == loop_disk && d.is_encrypted)
    {
        drives::lock(&d.crypt_device)?;
    }
    let _ = crate::fsops::sync_filesystem(Path::new("/"));
    delete_loop_device(loop_disk)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stub_drive(device: &str, label: &str, fs_type: &str, total_bytes: u64) -> Drive {
        Drive {
            name: crate::message::Message::raw(label).to_string(),
            device: device.to_string(),
            disk: "/dev/loop0".to_string(),
            disk_size_bytes: total_bytes,
            mount_point: String::new(),
            is_mounted: false,
            is_external: true,
            is_locked: false,
            is_encrypted: false,
            crypt_device: String::new(),
            fs_type: fs_type.to_string(),
            total_bytes,
            used_bytes: 0,
            free_bytes: total_bytes,
            total_str: String::new(),
            used_str: String::new(),
            free_str: String::new(),
            percent: 0.0,
            model: "disk.img".to_string(),
            provider: "loop".to_string(),
            icon: "disc".to_string(),
            online: true,
            routes: Vec::new(),
        }
    }

    #[test]
    fn recognizes_all_17_disk_image_extensions() {
        for ext in DISK_IMAGE_EXTS {
            let p = format!("/home/user/test.{ext}");
            assert!(is_disk_image_path(&p), "missing {ext}");
            assert_eq!(is_direct_mount_image_path(&p), *ext != "iso");
        }
        assert!(!is_disk_image_path("/home/user/archive.zip"));
        assert!(!is_disk_image_path(""));
    }

    #[test]
    fn filters_system_loop_paths() {
        assert!(is_system_path("/snap/firefox/123"));
        assert!(is_system_path("/var/lib/snapd/snaps/core22.snap"));
        assert!(is_system_path("/nix/store/abc-image.img"));
        assert!(is_system_path("/boot/efi"));
        assert!(!is_system_path("/home/user/Downloads/nixos.iso"));
    }

    #[test]
    fn deprioritizes_esp_and_boot_partitions() {
        let esp = stub_drive("/dev/loop0p1", "EFI", "vfat", 256 * 1024 * 1024);
        let root = stub_drive("/dev/loop0p2", "nixos", "ext4", 4 * 1024 * 1024 * 1024);
        let small_fat = stub_drive("/dev/loop0p3", "", "vfat", 64 * 1024 * 1024);
        let ordered = order_loop_partitions(vec![esp, small_fat, root]);
        assert_eq!(ordered[0].device, "/dev/loop0p2");
    }
}
