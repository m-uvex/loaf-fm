//! What a phone's (or other device's) own page shows: its connections and
//! battery, then its storage, folders and newest files. Every value comes from
//! a connection that reports it; anything a connection can't tell stays empty
//! so the page leaves it out.

use crate::{adb, kdeconnect, listing, mtp, nectarlink};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// The parts of a sidebar entry (`drives::Drive`) that identify a device.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct DeviceRef {
    pub device: String,
    pub routes: Vec<(String, String)>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Battery {
    pub level: u8,
    pub charging: bool,
}

/// Ordered best first, so the smallest one speaks for the whole device.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Online,
    Connecting,
    /// Plugged in, but USB debugging hasn't been allowed on the phone.
    Unauthorized,
    Offline,
    /// The app that owns the connection isn't running.
    Closed,
    Unplugged,
    Unpaired,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Connection {
    /// "adb", "mtp", "nectarlink" or "kdeconnect".
    pub source: &'static str,
    pub state: State,
    /// "usb", "lan", "relay", or empty when the source doesn't say.
    pub link: String,
    pub battery: Option<Battery>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Status {
    pub state: State,
    /// The connection `state` describes.
    pub source: &'static str,
    pub battery: Option<Battery>,
    pub connections: Vec<Connection>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Files {
    Ready,
    /// KDE Connect: reachable, its folder isn't mounted yet.
    Mount,
    /// NectarLink: file access is off for this phone.
    Off,
    /// MTP: the phone is locked or not set to transfer files.
    Locked,
    Unavailable,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Storage {
    pub name: String,
    pub total: u64,
    pub used: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Place {
    /// Known folder ("camera", "downloads", ...) the page names and draws, or
    /// "storage" for a memory card, which goes by `name`.
    pub id: String,
    pub name: String,
    pub path: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Recent {
    pub name: String,
    pub path: String,
    pub icon: String,
    pub size: u64,
    pub modified: i64,
    /// `image://thumb` id, empty when there is none to show.
    pub thumb_id: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Content {
    pub files: Files,
    pub storages: Vec<Storage>,
    pub places: Vec<Place>,
    pub recent: Vec<Recent>,
}

impl Content {
    fn without_files(files: Files, storages: Vec<Storage>) -> Self {
        Content {
            files,
            storages,
            places: Vec::new(),
            recent: Vec::new(),
        }
    }
}

const RECENT_MAX: usize = 12;
/// Files looked at per folder when each one costs a round trip to the phone.
const STAT_MAX: usize = 400;
const STAT_TIME: Duration = Duration::from_secs(3);

/// Known folders, in page order, with the paths phones and computers use.
const PLACES: &[(&str, &[&str])] = &[
    ("camera", &["DCIM/Camera", "DCIM"]),
    ("screenshots", &["DCIM/Screenshots", "Pictures/Screenshots"]),
    ("downloads", &["Download", "Downloads"]),
    ("documents", &["Documents"]),
    ("pictures", &["Pictures"]),
    ("videos", &["Movies", "Videos"]),
    ("music", &["Music"]),
    ("recordings", &["Recordings"]),
    ("desktop", &["Desktop"]),
];

const RECENT_PLACES: &[&str] = &["camera", "screenshots", "downloads", "documents"];

/// Every way to reach the device, the one Loaf opens first.
fn connections_of(device: &DeviceRef) -> Vec<(&'static str, String)> {
    let mut out: Vec<(&'static str, String)> = Vec::new();
    let mut add = |source: &'static str, id: &str| {
        if !out.iter().any(|(s, i)| *s == source && i == id) {
            out.push((source, id.to_string()));
        }
    };
    if let Some(loc) = mtp::Location::parse(&device.device) {
        match adb::serial_of(loc.udi()) {
            Some(serial) => add("adb", serial),
            None => add("mtp", &device.device),
        }
    } else if let Some(id) = nectarlink::parse_device_id(&device.device) {
        add("nectarlink", id);
    } else if let Some(id) = kdeconnect::parse_device_id(&device.device) {
        add("kdeconnect", id);
    }
    for (provider, id) in &device.routes {
        match provider.as_str() {
            "adb" => add("adb", id),
            "nectarlink" => add("nectarlink", id),
            "kdeconnect" => add("kdeconnect", id),
            _ => {}
        }
    }
    out
}

fn connection(source: &'static str, id: &str) -> Connection {
    let bare = |state, link: &str| Connection {
        source,
        state,
        link: link.to_string(),
        battery: None,
    };
    match source {
        "adb" => {
            let state = adb::state(id);
            Connection {
                battery: (state == State::Online).then(|| adb::battery(id)).flatten(),
                ..bare(state, "usb")
            }
        }
        "mtp" => {
            let found = crate::drives::parse_mtp_devices(&crate::native::list_kmtp_devices_json())
                .iter()
                .any(|d| d.device == id);
            bare(
                if found {
                    State::Online
                } else {
                    State::Unplugged
                },
                "usb",
            )
        }
        "nectarlink" => match nectarlink::find(id) {
            Err(_) => bare(State::Closed, ""),
            Ok(None) => bare(State::Unpaired, ""),
            Ok(Some(d)) => {
                let state = if d.is_online {
                    State::Online
                } else if d.link == "connecting" {
                    State::Connecting
                } else {
                    State::Offline
                };
                Connection {
                    // The app remembers the last level it heard. That says
                    // nothing about a phone that is away.
                    battery: d.battery.filter(|_| d.is_online),
                    ..bare(state, if d.is_online { &d.link } else { "" })
                }
            }
        },
        _ => {
            let state = kdeconnect::state(id);
            Connection {
                battery: (state == State::Online)
                    .then(|| kdeconnect::battery(id))
                    .flatten(),
                ..bare(state, "")
            }
        }
    }
}

fn summarize(connections: Vec<Connection>) -> Option<Status> {
    // min_by_key keeps the first of equals, which is the preferred connection.
    let best = connections.iter().min_by_key(|c| c.state)?;
    Some(Status {
        state: best.state,
        source: best.source,
        battery: connections.iter().find_map(|c| c.battery.clone()),
        connections,
    })
}

pub fn status(device: &DeviceRef) -> Option<Status> {
    summarize(
        connections_of(device)
            .iter()
            .map(|(source, id)| connection(source, id))
            .collect(),
    )
}

/// Storage, folders and newest files, from the first connection that has them.
/// Slow on a phone with full folders; call from a worker thread.
pub fn content(device: &DeviceRef, status: &Status) -> Content {
    let mut fallback = Content::without_files(Files::Unavailable, Vec::new());
    for (source, id) in connections_of(device) {
        let Some(live) = status
            .connections
            .iter()
            .find(|c| c.source == source && c.state == State::Online)
        else {
            continue;
        };
        let found = match source {
            "adb" => adb_content(&id),
            "mtp" => mtp_content(&id),
            "nectarlink" => nectarlink_content(&id, &live.link),
            _ => kdeconnect_content(&id),
        };
        if found.files == Files::Ready {
            return found;
        }
        if fallback.files == Files::Unavailable {
            fallback = found;
        }
    }
    fallback
}

fn adb_content(serial: &str) -> Content {
    let Some(root) = adb::root(serial) else {
        return Content::without_files(Files::Unavailable, Vec::new());
    };
    let storages = adb::storages(serial);
    let mut content = location_content(&root, storages);
    if content.files == Files::Ready {
        content.recent = location_recent(&content.places);
    }
    content
}

fn mtp_content(url: &str) -> Content {
    let Some(root) = mtp::Location::parse(url) else {
        return Content::without_files(Files::Unavailable, Vec::new());
    };
    let storages = crate::drives::parse_mtp_devices(&crate::native::list_kmtp_devices_json())
        .into_iter()
        .filter(|d| d.device == url && d.total_bytes > 0)
        .map(|d| Storage {
            name: String::new(),
            total: d.total_bytes,
            used: d.used_bytes,
        })
        .collect();
    // No newest files here: the MTP daemon answers one request at a time, and
    // listing a full camera folder would hold up opening any folder for
    // half a minute.
    location_content(&root, storages)
}

/// Folders of a phone browsed through `mtp://` locations (MTP and ADB).
fn location_content(root: &mtp::Location, storages: Vec<Storage>) -> Content {
    let volumes: Vec<String> = match mtp::list(root) {
        Ok(entries) => entries.into_iter().map(|e| e.name).collect(),
        Err(_) => return Content::without_files(Files::Locked, storages),
    };
    let dirs = |loc: &mtp::Location| -> Vec<String> {
        mtp::list(loc)
            .unwrap_or_default()
            .into_iter()
            .filter(|e| e.is_dir)
            .map(|e| e.name)
            .collect()
    };
    let mut places = Vec::new();
    let mut main_done = false;
    for volume in volumes {
        let Some(base) = root.child(&volume) else {
            continue;
        };
        let top = dirs(&base);
        if !main_done && has_known_folder(&top) {
            main_done = true;
            let known = known_places(&top, |sub| {
                base.child(sub).map(|l| dirs(&l)).unwrap_or_default()
            });
            for (id, rel) in known {
                let loc = rel
                    .split('/')
                    .try_fold(base.clone(), |loc, part| loc.child(part));
                if let Some(loc) = loc {
                    places.push(Place {
                        id: id.to_string(),
                        name: String::new(),
                        path: loc.url(),
                    });
                }
            }
        } else {
            places.push(Place {
                id: "storage".to_string(),
                name: volume,
                path: base.url(),
            });
        }
    }
    Content {
        files: Files::Ready,
        storages,
        places,
        recent: Vec::new(),
    }
}

fn location_recent(places: &[Place]) -> Vec<Recent> {
    let found = places
        .iter()
        .filter(|p| RECENT_PLACES.contains(&p.id.as_str()))
        .filter_map(|p| mtp::Location::parse(&p.path))
        .flat_map(|loc| mtp::list(&loc).unwrap_or_default())
        .filter(|e| !e.is_dir && !e.is_hidden)
        .map(|e| Recent {
            name: e.name,
            path: e.path,
            icon: e.icon.to_string(),
            size: e.size,
            modified: e.modified,
            thumb_id: String::new(),
        })
        .collect();
    newest(found)
}

fn nectarlink_content(id: &str, link: &str) -> Content {
    let mount = nectarlink::find(id)
        .ok()
        .flatten()
        .and_then(|d| nectarlink::mount_path(&d.id, &d.name));
    let Some(mount) = mount else {
        return Content::without_files(Files::Off, Vec::new());
    };
    // No storage: the app's mount answers statvfs with a made-up size, the
    // same for every phone. Thumbnails read whole photos, so none over the
    // relay, where that is somebody's mobile data.
    folder_content(Path::new(&mount), Vec::new(), link != "relay")
}

fn kdeconnect_content(id: &str) -> Content {
    let Some(mount) = kdeconnect::mount_point(id) else {
        return Content::without_files(Files::Mount, Vec::new());
    };
    let storages = crate::drives::statvfs(&mount)
        .and_then(|(total, free)| sshfs_storage(total, free))
        .into_iter()
        .collect();
    folder_content(Path::new(&mount), storages, true)
}

/// sshfs reports an empty disk when the phone's server can't tell its size.
fn sshfs_storage(total: u64, free: u64) -> Option<Storage> {
    (total > 0 && free < total).then(|| Storage {
        name: String::new(),
        total,
        used: total - free,
    })
}

fn child_dirs(dir: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

/// The folder inside a mount that holds DCIM, Download and the rest. KDE
/// Connect mounts the phone's whole file system, or one folder per storage.
fn storage_root(mount: &Path) -> PathBuf {
    let top = child_dirs(mount);
    if has_known_folder(&top) {
        return mount.to_path_buf();
    }
    std::iter::once(mount.join("storage/emulated/0"))
        .chain(top.iter().take(8).map(|name| mount.join(name)))
        .find(|dir| has_known_folder(&child_dirs(dir)))
        .unwrap_or_else(|| mount.to_path_buf())
}

fn folder_content(mount: &Path, storages: Vec<Storage>, thumbs: bool) -> Content {
    let root = storage_root(mount);
    let places: Vec<Place> = known_places(&child_dirs(&root), |sub| child_dirs(&root.join(sub)))
        .into_iter()
        .map(|(id, rel)| Place {
            id: id.to_string(),
            name: String::new(),
            path: root.join(rel).to_string_lossy().into_owned(),
        })
        .collect();
    let recent = places
        .iter()
        .filter(|p| RECENT_PLACES.contains(&p.id.as_str()))
        .flat_map(|p| folder_recent(Path::new(&p.path), thumbs))
        .collect();
    Content {
        files: Files::Ready,
        storages,
        recent: newest(recent),
        places,
    }
}

/// Sorts camera and screenshot names by the date in them, whatever prefix
/// (IMG_, VID_, PXL_, Screenshot_) comes first.
fn date_digits(name: &str) -> String {
    name.chars().filter(char::is_ascii_digit).take(14).collect()
}

fn folder_recent(dir: &Path, thumbs: bool) -> Vec<Recent> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|name| !name.starts_with('.'))
        .collect();
    // Newest names first, so running out of time drops the oldest files.
    names.sort_by_cached_key(|name| std::cmp::Reverse(date_digits(name)));
    let until = Instant::now() + STAT_TIME;
    let mut out = Vec::new();
    for name in names.into_iter().take(STAT_MAX) {
        if Instant::now() > until {
            break;
        }
        let path = dir.join(&name);
        let Ok(meta) = path.metadata() else {
            continue;
        };
        let path = path.to_string_lossy().into_owned();
        let modified = std::os::unix::fs::MetadataExt::mtime(&meta);
        let ext = listing::extension(&name);
        let has_thumb = thumbs && (listing::is_image_ext(&ext) || listing::is_video_ext(&ext));
        out.push(Recent {
            icon: listing::classify(&name, false).0.to_string(),
            size: meta.len(),
            modified,
            thumb_id: if has_thumb {
                format!("{}-{}", crate::pane::hex_path(&path), modified)
            } else {
                String::new()
            },
            name,
            path,
        });
    }
    out
}

fn newest(mut files: Vec<Recent>) -> Vec<Recent> {
    files.sort_by(|a, b| {
        b.modified
            .cmp(&a.modified)
            .then_with(|| a.name.cmp(&b.name))
    });
    files.truncate(RECENT_MAX);
    files
}

fn has_known_folder(top: &[String]) -> bool {
    PLACES
        .iter()
        .flat_map(|(_, paths)| paths.iter())
        .any(|path| top.iter().any(|name| name == path))
}

/// The known folders that exist, as (id, path below the storage root).
/// `subdirs` lists one folder of the root; it is asked at most once per folder.
fn known_places(
    top: &[String],
    subdirs: impl Fn(&str) -> Vec<String>,
) -> Vec<(&'static str, &'static str)> {
    let mut listed: Vec<(&str, Vec<String>)> = Vec::new();
    let mut out = Vec::new();
    for (id, paths) in PLACES {
        let hit = paths.iter().find(|path| match path.split_once('/') {
            None => top.iter().any(|name| name == *path),
            Some((parent, child)) => {
                if !top.iter().any(|name| name == parent) {
                    return false;
                }
                if !listed.iter().any(|(p, _)| *p == parent) {
                    listed.push((parent, subdirs(parent)));
                }
                listed
                    .iter()
                    .any(|(p, names)| *p == parent && names.iter().any(|n| n == child))
            }
        });
        if let Some(path) = hit {
            out.push((*id, *path));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    fn conn(source: &'static str, state: State, battery: Option<u8>) -> Connection {
        Connection {
            source,
            state,
            link: String::new(),
            battery: battery.map(|level| Battery {
                level,
                charging: false,
            }),
        }
    }

    #[test]
    fn places_are_the_ones_the_device_has() {
        let found = known_places(&names(&["DCIM", "Download", "Pictures"]), |sub| match sub {
            "DCIM" => names(&["Camera"]),
            "Pictures" => names(&["Screenshots"]),
            _ => vec![],
        });
        assert_eq!(
            found,
            vec![
                ("camera", "DCIM/Camera"),
                ("screenshots", "Pictures/Screenshots"),
                ("downloads", "Download"),
                ("pictures", "Pictures"),
            ]
        );
        assert!(known_places(&names(&["Android"]), |_| vec![]).is_empty());
    }

    #[test]
    fn camera_falls_back_to_dcim() {
        assert_eq!(
            known_places(&names(&["DCIM"]), |_| vec![]),
            vec![("camera", "DCIM")]
        );
    }

    #[test]
    fn best_connection_speaks_for_the_device() {
        let s = summarize(vec![
            conn("nectarlink", State::Offline, None),
            conn("kdeconnect", State::Online, Some(61)),
        ])
        .expect("status");
        assert_eq!((s.source, s.state), ("kdeconnect", State::Online));
        assert_eq!(s.battery.map(|b| b.level), Some(61));

        let s = summarize(vec![
            conn("nectarlink", State::Online, None),
            conn("kdeconnect", State::Online, None),
        ])
        .expect("status");
        assert_eq!(s.source, "nectarlink");
        assert!(summarize(vec![]).is_none());
    }

    #[test]
    fn connections_come_from_the_entry_and_its_routes_once() {
        let device = DeviceRef {
            device: "nectarlink://abc".into(),
            routes: vec![
                ("nectarlink".into(), "abc".into()),
                ("kdeconnect".into(), "0a1b".into()),
            ],
        };
        assert_eq!(
            connections_of(&device),
            vec![
                ("nectarlink", "abc".to_string()),
                ("kdeconnect", "0a1b".to_string())
            ]
        );
    }

    #[test]
    fn sshfs_placeholder_size_is_not_a_storage() {
        assert_eq!(sshfs_storage(1000, 1000), None);
        assert_eq!(sshfs_storage(0, 0), None);
        assert_eq!(sshfs_storage(1000, 400).map(|s| s.used), Some(600));
    }

    #[test]
    fn mounted_phone_lists_places_and_newest_files() {
        let mount = std::env::temp_dir().join(format!("loaf-device-page-{}", std::process::id()));
        let root = mount.join("storage/emulated/0");
        std::fs::create_dir_all(root.join("DCIM/Camera")).unwrap();
        std::fs::create_dir_all(root.join("Download")).unwrap();
        let write = |rel: &str, age: u64| {
            let file = std::fs::File::create(root.join(rel)).unwrap();
            file.set_modified(std::time::SystemTime::now() - Duration::from_secs(age))
                .unwrap();
        };
        write("DCIM/Camera/IMG_20260102_101010.jpg", 50);
        write("Download/ticket.pdf", 10);
        write("Download/.pending", 1);

        let content = folder_content(&mount, vec![], true);
        let no_thumbs = folder_content(&mount, vec![], false);
        std::fs::remove_dir_all(&mount).unwrap();

        let ids: Vec<&str> = content.places.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, ["camera", "downloads"]);
        let recent: Vec<&str> = content.recent.iter().map(|r| r.name.as_str()).collect();
        assert_eq!(recent, ["ticket.pdf", "IMG_20260102_101010.jpg"]);
        assert!(content.recent[0].thumb_id.is_empty());
        assert!(!content.recent[1].thumb_id.is_empty());
        assert!(no_thumbs.recent.iter().all(|r| r.thumb_id.is_empty()));
    }

    #[test]
    fn camera_names_sort_by_their_date() {
        assert!(date_digits("IMG_20260201_090000.jpg") > date_digits("VID_20260101_090000.mp4"));
    }
}
