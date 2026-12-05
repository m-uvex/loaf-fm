# Recursion & Beyond-the-Directory Syscall Trace

**Definitive conclusion (`verified`):** **YES** — Loaf-FM C++26 (`0.6.0`, commit `0d79591`) walks folders **recursively** whenever the user single-clicks a folder, double-clicks/opens a folder, clicks a sidebar bookmark, navigates Back/Forward, switches tabs, or opens Properties. This is a **new regression in the C++26 port** — Rust `0.5.1` performed **zero** recursive walks on single-click or directory open (see [rust-comparison.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/rust-comparison.md)).

---

## 1. Isolated `strace` Measurement Matrix (Unmodified `build/production/loaf`)

Each action was run in an isolated temp `HOME`/`XDG_*` under `strace -f -e trace=openat,getdents64,statx,newfstatat,lstat,stat,inotify_add_watch,inotify_rm_watch,execve,read`. Before triggering each action, the QML driver waited for `eng.directory_size_state === "ready"` in the starting directory and emitted an `AUDIT_ACTION_START` marker into stderr/trace so setup syscalls are excluded.

Reproduce: `python3 docs/review/cpu-memory-audit/harness/recheck_phase1.py`

| # | Action | Window (s) | Dirs beyond displayed | `getdents64` | `stat` beyond depth 1 | Max depth below displayed | `inotify` `+ / -` | `mountinfo` opens | `execve` (post-marker) | Verdict |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 01 | Single-click regular file (`Desktop/doc_000.md`) | 1.21 | `0` | `0` | `0` | `0` | `0 / 0` | `0` | `0` | No recursion |
| 02 | **Single-click folder (`Desktop/subtree_1k`, 10×100)** | 2.51 | **`11`** | **`22`** | **`1,010`** | **`3`** | `0 / 0` | `0` | `0` | **RECURSIVE (`mSelSizeLane`)** |
| 03 | **Single-click folder (`Desktop/subtree_10k`, 50×200)** | 5.07 | **`40`** (mid-walk) | **`78`** | **`7,810`** | **`3`** | `0 / 0` | `0` | `0` | **RECURSIVE (`mSelSizeLane`)** |
| 04 | **Double-click open (`Desktop/subtree_1k`)** | 2.10 | **`10`** | **`26`** | **`1,000`** | **`2`** | `2 / 2` | `1` | `0` | **RECURSIVE (`mDirSizeLane`)** |
| 05 | **Double-click open (`Desktop/subtree_10k`)** | 3.61 | **`50`** | **`108`** | **`10,475`** | **`2`** | `2 / 2` | `1` | `0` | **RECURSIVE (`mDirSizeLane`)** |
| 06 | Sidebar open `Pictures` (1,206 files, 2 subdirs) | 6.90 | **`2`** | `94` | **`460`** | **`2`** | `6 / 3` | `6` | `3` (startup*) | **RECURSIVE (`mDirSizeLane`)** |
| 07 | **Sidebar open `Documents` (104,151 files)** | 10.20 | **`2,019`** (mid-walk) | **`4,121`** | **`9,807+`** | **`14`** | `6 / 3` | `6` | `3` (startup*) | **RECURSIVE (`mDirSizeLane`, unbounded)** |
| 08 | **Back / Forward (`subtree_1k` ↔ `symlink-loops`)** | 3.15 | **`11`** | **`32`** | **`1,020`** | **`3`** | `4 / 4` | `2` | `0` | **RECURSIVE (`mDirSizeLane`)** |
| 09 | **Tab switch (`subtree_1k` ↔ `deep-tree`)** | 2.66 | **`12`** | **`52`** | **`71`** | **`13`** | `6 / 6` | `2` | `0` | **RECURSIVE (`switchTab` → `startScan`)** |
| 10 | Scroll through `Pictures` (grid view) | 3.96 | `0` | `0` | `0` | `0` | `0 / 0` | `0` | `0` | No recursion |
| 11 | Open `Properties` on `subtree_1k` | 2.85 | **`11`** | **`24`** | **`1,010`** | **`3`** | `0 / 0` | `1` | `0` | **RECURSIVE (`start_dir_size`)** |
| 12 | Open `Quick Look` on `subtree_1k` | 1.53 | `1` | `2` | `0` | `1` | `0 / 0` | `0` | `0` | Shallow 1-level count only |
| 13 | Open `Quick Look` on archive (`.7z`) | 2.09 | `0` | `2` | `0` | `0` | `0 / 0` | `0` | `2` (`7z l -slt`) | Archive listing (async) |
| 14 | Open `Documents/symlink-loops` | 8.24 | `2` (`dir_a`, `dir_b`) | `84` | `2` | `2` | `6 / 3` | `6` | `3` (startup*) | **Safe:** `lstat` skips `S_ISLNK` |
| 15 | **Open `Documents/deep-tree` (12 nested dirs)** | 5.55 | **`12`** | **`104`** | **`71`** | **`13`** | `6 / 3` | `6` | `3` (startup*) | **RECURSIVE (unbounded depth)** |
| 16 | Open `Videos` (thumbnailers enabled) | 7.53 | `1` (`Audio/`) | `116` | `10` | `2` | `6 / 3` | `6` | **`9`** (3 startup* + **6 `ffmpegthumbnailer`**) | Recursive `Audio/` + external video thumb |
| 17 | Open `Documents/PDFs` (thumbnailers enabled) | 7.29 | `0` | `150` | `0` | `0` | `6 / 3` | `6` | **`7`** (3 startup* + **4 `evince-thumbnailer`**) | External PDF thumb |

\* Actions 06, 07, 14–17 launched directly from empty startup dir and completed the one-time startup `gsettings` (2×: `color-scheme`, `icon-theme`) and `lsblk -J` (1×) inside the trace window. No subsequent navigations re-spawned them.

### Sample `strace` Evidence Excerpt (`02_single_click_folder_1k`)
Clicking once on `Desktop/subtree_1k` (without opening it) opened:
```
/tmp/loaf-cpu-memory-audit/datasets/Desktop/subtree_1k
/tmp/loaf-cpu-memory-audit/datasets/Desktop/subtree_1k/dir_00
/tmp/loaf-cpu-memory-audit/datasets/Desktop/subtree_1k/dir_01
... (all 10 subdirectories + 1,010 lstat calls down to depth 3)
```
Clicking `Documents` in the sidebar (`07_sidebar_open_documents_104k_tree`) immediately descended into:
```
.../Documents/PDFs
.../Documents/deep-tree/level_00/level_01/.../level_11   (depth 14)
.../Documents/many-subfolders/sub_0000 ... sub_1999      (2,000 subdirs)
.../Documents/hundred-k/file_00000 ...                   (still walking at 10 s cutoff)
```

---

## 2. Complete Inventory of Code Paths Touching Beyond the Displayed Directory

| # | Code Path (`file:line`) | Trigger | Thread | Depth & Bound | Cancellable? | Measured Cost (1k / 10k) | Status |
|---|---|---|---|---|---|---|---|
| 1 | `CFilePaneModel::startScan()` (`cpp/src/fs/file_pane_model.cpp:1753`) → `mDirSizeLane.request({loc.path}, loc.path, ...)` → `measureOne()` (`cpp/src/fs/size_totals.cpp:39-73`) | Every directory open, refresh, Back/Forward, and **`switchTab()`** (`restoreState` → `navigateTo` → `startScan`) | Global `QThreadPool` via `QtConcurrent::run` | **Unbounded depth & entry count.** Skips recursion *only* if `loc.path` is a mount root in `/proc/self/mountinfo` (`size_totals.cpp:75-88`) — never skips `~/Downloads`, `~/Documents`, `~/Pictures`, `~/Desktop`. | Generation-checked between entries (`size_totals.cpp:40,64`); cannot interrupt blocking `lstat`/`getdents64` on slow/network FS. | 1k: `10` dirs, `1,000` stats (`<0.2 s`); 10k: `50` dirs, `10,475` stats (`~1.5 s`); 104k: `>10 s` continuous I/O + CPU | `verified` |
| 2 | `CFilePaneModel::select_single()` (`file_pane_model.cpp:1148`) → `notifySelectionChanged()` → `updateSelectionSize()` (`file_pane_model.cpp:1293-1320`) → `mSelSizeLane.request(fsPaths, std::nullopt, ...)` → `measureOne()` (`size_totals.cpp:39-73`) | **Every single-click** or keyboard cursor move onto a folder (or multi-selection containing folders) | Global `QThreadPool` | **Unbounded depth & entry count.** Passes `dirRoot = std::nullopt`, so **even mount roots are walked recursively** if selected! | Generation-checked between entries. | 1k: `11` dirs, `1,010` stats; 10k: `40+` dirs, `7,810+` stats in 5 s | `verified` |
| 3 | `CLoafCore::start_dir_size()` (`cpp/src/core/loaf_core.cpp:1347`) → `measureDetailed()` (`size_totals.cpp:102-110`) | Opening `PropertiesDialog.qml:70` on a folder | `QThreadPool` | Unbounded depth & count; `lstat` skips symlinks (`S_ISLNK`). | Yes (generation token cancelled when dialog closes). | 1k: `11` dirs, `1,010` stats | `verified` (intentional when user explicitly asks for Properties) |
| 4 | `CFilePaneModel::startMetadataExtraction()` (`file_pane_model.cpp:1528-1559`) → `CFileInfoProvider::extractBatch()` (`cpp/src/desktop/file_info_provider.cpp:654-754`) | Opening any directory when ≥1 extended list column (e.g. `dimensions`, `duration`, `author`, `camera`) is visible | `QThreadPool` + `QProcess` (`exiftool`) | Single directory, **all `mVisibleRows`** (not viewport-bounded); spawns `exiftool` in 200-file batches. | Only checked *between* 200-file batches, NOT while `exiftool` is running or on navigation away. | Default cols: `0` cost. With extra cols (`04_extra_cols_on`): `428` `exiftool` samples, `921.8 MB` peak child RSS, `+41.8 MB` live heap, **300 s timeout** on 100k dir. | `verified` |
| 5 | `CLoafCore::item_info()` / Quick Look on folder (`cpp/src/core/loaf_core.cpp`) | Pressing `Space` (Quick Look) on a folder | Background worker | **Depth 1 only** (counts immediate children). | Fast (`2` `getdents64`). | 1k: `1` dir opened, `0` depth>1 stats | `verified` (safe) |
| 6 | Quick Look on archive (`cpp/src/archive/...`) | Pressing `Space` on `.zip`/`.7z`/`.tar.*` | Background `QProcess` (`7z l -slt`) | Archive contents only. | Bounded to archive. | `2` `execve`s (`7z` wrapper + binary) | `verified` (intentional) |
| 7 | `CThumbnailProvider::evictCache()` (`cpp/src/desktop/thumbnail_provider.cpp:507-546`) | Every `256` thumbnail stores (`kEvictEveryNStores`) | Synchronously on thumbnail `QThreadPool` thread | Scans 5 subdirs (`normal`, `large`, `x-large`, `xx-large`, `fail/loaf-1.0`) under `$XDG_CACHE_HOME/thumbnails`. | Non-cancellable; gated by `gThumbnailEvictRunning`. | Scales linearly with total cached thumbnails (up to 512 MiB cap). | `verified` (code inspection) |
| 8 | `CFolderWatcher` (`inotify`) | Directory open / tab switch / navigation | Qt `QFileSystemWatcher` / `inotify` | **Non-recursive** — watches displayed directory + config dir + `/dev/disk/by-uuid` only. | Properly removed on navigation (`+2/-2`, `+4/-4`, `+6/-6`). | Negligible; 500-file burst coalesced to `4` `getdents64`. | `verified` (refutes Hypothesis 5) |
| 9 | `isMountRoot()` (`size_totals.cpp:75-88`) | Once per directory open inside `CSizeLane` | `QThreadPool` | Reads `/proc/self/mountinfo` (`<4 KB`). | N/A | 1 `openat` per navigation (`<0.2 ms`). | `verified` (negligible) |

---

## 3. Why `CSizeLane` Hurts Both Responsiveness and Memory

1. **Status-bar directory size (`mDirSizeLane`) is almost never worth an unbounded walk:** Opening `~/Documents` or `~/Downloads` immediately traverses every nested project folder, git checkout, or `node_modules` tree just to show a total byte count in the status bar. On `Documents` (104k entries), it consumed `4,121` `getdents64` calls and `9,807+` `lstat` calls before the 10 s window even finished, and accounted for **`5.9%` of all browsing CPU samples** (`cpu-profile.md`) and the entire **+33% CPU regression** vs Rust `0.5.1`.
2. **Single-click selection size (`mSelSizeLane`) has zero debounce and zero mount-root guard:** Clicking or arrow-keying across folders in `Desktop` or `~` spawns recursive walks on every highlight change — even when the user is just navigating with arrow keys to double-click a folder.
3. **Tab switches re-trigger full scans AND recursive walks:** `09_tab_switch` proved that switching between already-open tabs calls `startScan()` → `mDirSizeLane.request()`, re-walking `deep-tree` (12 levels, `71` stats) on every tab switch.
4. **Symlink loop safety (`14_open_symlink_loops`):** Confirmed **safe** — `measureOne()` uses `::lstat()` and returns immediately on `S_ISLNK` (`size_totals.cpp:47-50`), so self-referential and mutual symlink cycles do not loop infinitely.
