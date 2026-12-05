# Ranked Fix Proposals, Expected Impact & Verification Targets

**Operating mode:** Proposals only — **no fixes have been applied** to the main tree. Every expected saving below is backed by direct ablation or prototype benchmark measurements on HEAD (`0d79591`).

---

## 1. Ranked Fix Matrix (Impact vs Risk)

| Rank | Fix | Targets | Measured Expected Impact | Risk | Files Touched |
|---:|---|---|---|---|---|
| **P0-1** | **Configure glibc allocator at startup (`mallopt` + idle `malloc_trim`)** | Memory retention (#1 cause) | **`-91.8 MB` settled (1 cycle)**, **`-124.8 MB` settled / `-112.1 MB` peak (4-cycle soak)**; `anon_mmap_arenas` `143.9 → 9.0 MB` (`20`/`21_mallopt_mmap128k`) | **Very Low** | `cpp/src/main.cpp`, `cpp/src/desktop/thumbnail_provider.cpp` |
| **P0-2** | **Stop unbounded recursive `CSizeLane` walks on click / open / tab switch** | Recursion (#1 port regression) + CPU (+33% vs Rust) | Eliminates **`11–2,019` beyond-dir opens** and **`1,000–10,475+` `lstat` calls** per click/navigation; recovers ~**`-6%` to `-25%` browsing CPU** | **Low** | `cpp/src/fs/file_pane_model.cpp`, `cpp/src/fs/size_totals.cpp` |
| **P0-3** | **Eliminate full-resolution PNG decode spikes & wasted `QMimeDatabase` calls** | Memory peak (#2 cause: `96 MB` heap) + CPU (`14.9%` `libpng16`) | **`-31.5 MB` peak / `-48.3 MB` settled** (`06_decode_strict_cap`), eliminates **`182,528` `QString` allocs** (`heaptrack`), fixes silent 24 MP PNG failures | **Low–Med** | `cpp/src/desktop/thumbnail_provider.cpp` |
| **P0-4** | **Disable QML `Image.cache` on `image://thumb/` + cap `QPixmapCache` at 4–8 MB** | Memory retention (#3 cause) | **`-19.5 MB` peak / `-18.4 MB` settled** (`07_qml_thumb_cache_off`) | **Very Low** | `qml/filepane/FileGridCard.qml`, `qml/filepane/FilePane.qml`, `cpp/src/main.cpp` |
| **P1-5** | **Replace `ffmpegthumbnailer` with FFmpeg C libraries (`libav*`) + recycled helper** | Video CPU/latency + hidden child RSS (`72 MB`) | **6×–11× video throughput** (`51.5–90.1` vs `8.5 fps`), **18–20× lower p50** (`11.3–12.8` vs `229.6 ms`), **5.5× lower CPU/item**, `+1.5 MB` host RSS in helper | **Medium** | New `cpp/src/desktop/ffmpeg_thumbnail_renderer.*`, `thumbnail_worker_main.cpp`, `CMakeLists.txt`, `nix/default.nix` |
| **P1-6** | **Replace `evince-thumbnailer` with chosen PDF backend (MuPDF *or* Qt PDF — pending Decision 5)** | PDF CPU/latency + hidden child RSS | **MuPDF:** `14×–26×` throughput (`88.8–167.9` vs `6.4 fps`), `30×` lower p95 (`11` vs `352 ms`), `10×` lower CPU. **Qt PDF:** `9×–10×` throughput (`56.5–64.3 fps`), no license change | **Medium** (License if MuPDF) | New `cpp/src/desktop/pdf_thumbnail_renderer.*`, `CMakeLists.txt`, `nix/default.nix` |
| **P1-7** | **Bundle `qt6.qtimageformats` in `nix/default.nix:qtEnv`** | Broken WebP thumbs + wasted `1.77 s` CPU | Fixes all `189` failed WebP thumbnails and stops writing permanent fail markers for valid WebP files | **Very Low** | `nix/default.nix` |
| **P2-8** | **Viewport-bound & cancellable `startMetadataExtraction()` (`exiftool`)** | Extra-column memory (`+69 MB` / `+41.8 MB` live) & 300 s stall on 100k dir | Eliminates `921.8 MB` `exiftool` child spike and 300 s freeze when extra list columns are enabled | **Low–Med** | `cpp/src/fs/file_pane_model.cpp`, `cpp/src/desktop/file_info_provider.cpp` |
| **P2-9** | **Fix tab-switch full rescan & make `evictCache` asynchronous** | Unnecessary I/O on tab switches and every 256th thumb store | Eliminates `switchTab` re-scans (`09_tab_switch`) and prevents cache eviction from stalling a thumbnail worker | **Low** | `cpp/src/fs/file_pane_model.cpp`, `cpp/src/desktop/thumbnail_provider.cpp` |

---

## 2. Detailed Fix Designs & Exact Unapplied Patches

### P0-1: glibc Allocator Tuning + Debounced Idle `malloc_trim(0)`
**Root cause:** Without `mallopt`, 8 glibc arenas + dynamic `M_MMAP_THRESHOLD` expansion trap `115–149 MB` of freed heap forever (`attribution.md`).
**Where:** `cpp/src/main.cpp` (top of `main()`, before `QGuiApplication` / thread creation) and a single-shot debounced trim (`2 s` after directory change / thumbnail queue drain).

```cpp
// cpp/src/main.cpp — before QGuiApplication creation (Linux / glibc only)
#if defined(__GLIBC__)
#include <malloc.h>
#endif

// Inside main():
#if defined(__GLIBC__)
    ::mallopt(M_ARENA_MAX, 2);
    ::mallopt(M_MMAP_THRESHOLD, 128 * 1024);
    ::mallopt(M_TRIM_THRESHOLD, 128 * 1024);
#endif
```
And on idle drain (e.g., when thumbnail active count reaches 0 and 2 s elapse, or after leaving a directory >5,000 entries):
```cpp
#if defined(__GLIBC__)
    ::malloc_trim(0);
#endif
```
- **Measured result (`20`/`21_mallopt_mmap128k`):** Settled RSS dropped **`236.78 → 145.01 MB` (-91.8 MB, 1c)** and **`271.83 → 147.07 MB` (-124.8 MB, 4c)**; peak RSS dropped **`327.36 → 215.29 MB` (-112.1 MB, 4c)** with `+0.69 MB/cycle` slope across 4 cycles.
- **Note on CPU trade-off:** Fixed `128 KiB` mmap threshold added ~`+1.5 s` across 63 s (`21.08` vs `19.54 s`) because large buffers invoke `mmap`/`munmap` syscalls — a negligible trade-off for returning `125 MB` of RSS, and testing `256 KiB` or `512 KiB` during implementation can fine-tune the syscall rate.

---

### P0-2: Remove Unbounded Recursive `CSizeLane` Walks on Navigation & Single-Click
**Root cause:** `CFilePaneModel::startScan()` (`cpp/src/fs/file_pane_model.cpp:1753`) and `updateSelectionSize()` (`file_pane_model.cpp:1293-1320`) walk entire subtrees unboundedly via `measureOne()` (`cpp/src/fs/size_totals.cpp:39-73`).

**Proposed behavior (matching Rust `0.5.1` + Nautilus/Dolphin):**
1. **Directory status bar (`startScan()`):** Compute **immediate-entry sum only** (regular files already scanned by `CDirectoryScanner`, zero extra syscalls) + item count (`N items, X.Y MB` or `N items`). Do **not** launch recursive `mDirSizeLane` automatically on directory open, refresh, Back/Forward, or tab switch.
2. **Single-click folder selection (`updateSelectionSize()`):** Sum regular selected files immediately in O(selected); for selected folders, show folder count (e.g. `1 folder` or shallow immediate item count) instead of launching recursive `mSelSizeLane`. Only run recursive `measureDetailed()` when the user **explicitly opens Properties** (`CLoafCore::start_dir_size()`), or clicks an explicit "Calculate size" action.
3. **Safety bounds inside `measureOne()` (`size_totals.cpp:39-73`):** Even for explicit Properties calculations, enforce a maximum depth guard (e.g. `kMaxDepth = 64`), device-ID crossing option (`st_dev` guard so bind/network submounts aren't accidentally traversed), and cooperative progress reporting every 512 entries.

---

### P0-3: Fix Full-Resolution PNG Decode & Defer `QMimeDatabase` Probing
**Root cause:** `CThumbnailWork::generate()` (`cpp/src/desktop/thumbnail_provider.cpp:328-342`) calls `mimeDb.mimeTypeForFile(info)` unconditionally before `QImageReader::canRead()` (`182,528` wasted `QString` allocs), and `QPngHandler` ignores `setScaledSize()`, allocating `48 MB` per 12 MP PNG and failing 24 MP PNGs against `setAllocationLimit(64)`.

**Proposed changes in `cpp/src/desktop/thumbnail_provider.cpp`:**
1. **Move `QMimeDatabase::mimeTypeForFile(info)` *after* `QImageReader` fails** (`line 346`), using fast extension pre-filtering first.
2. **Detect non-downscaling formats (`!reader.supportsOption(QImageIOHandler::ScaledSize)`):**
   - For formats supporting native scaled decode (JPEG via `libjpeg-turbo` DCT scaling, WebP via `libwebp` scaled decode, SVG): keep `reader.setScaledSize(...)` in-process with `allocationLimit = 32 MiB`.
   - For PNGs where `full.width() * full.height() > 4'000'000` (e.g. 4K/12 MP/24 MP PNGs): decode via a **streaming `libpng` row-by-row reader (`png_read_row`)** that downsamples into a `256×256` target buffer using only ~`width × 4 bytes` (~`24 KB` per row instead of `48–96 MB` full RGBA!). This both eliminates the `96 MB` peak heap spike **and** allows 24 MP+ PNGs to thumbnail cleanly instead of failing.
3. **Cooperative cancellation before PNG encode/store (`thumbnail_provider.cpp:302,389`):** Check `stopped()` immediately before `img.scaled()` and `store()` so cancelled jobs skip PNG compression and disk I/O.

---

### P0-4: Disable QML `Image.cache` on Disk-Backed Thumbnails + Cap `QPixmapCache`
**Root cause:** `qml/filepane/FileGridCard.qml:163` sets `cache: true` on `image://thumb/...`, pinning decoded thumbnails in QML's global pixmap cache even after navigating away, while thumbnails are already cached on disk (`~/.cache/thumbnails/`).

```diff
--- a/qml/filepane/FileGridCard.qml
+++ b/qml/filepane/FileGridCard.qml
@@ -160,7 +160,7 @@
                     sourceSize.width: viewPane ? viewPane.thumbBox : 64
                     sourceSize.height: viewPane ? viewPane.thumbBox : 64
                     asynchronous: true
-                    cache: true
+                    cache: false
```
Also verify `qml/filepane/FilePane.qml:2341` (list row thumbnail `Image`) sets `cache: false`, and cap `QPixmapCache::setCacheLimit(4096)` (4 MiB) in `cpp/src/main.cpp` (preserving fast caching for small UI icons while bounding retained memory).
- **Measured result (`07_qml_thumb_cache_off`):** **`-19.5 MB` peak / `-18.4 MB` settled RSS**.

---

### P1-5 & P1-6: Native Video (FFmpeg) & PDF (MuPDF or Qt PDF) Backends via Recycled Helper
- Architecture, benchmarks, and C++26 class design: [thumbnail-backends.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/thumbnail-backends.md).
- Keep pool concurrency at **2** (`qBound(1, QThread::idealThreadCount() / 2, 2)` — ablation `10_thumb_pool_4` showed pool=4 adds `+14 MB` RSS and `+28%` CPU with minimal latency benefit).
- Recycle each `loaf_thumb_worker` every 32–64 jobs with `RLIMIT_AS = 512 MiB` (or cgroup v2 `memory.max` if Qt PDF is selected) and `10 s` per-item timeout.

---

### P1-7: Add `qt6.qtimageformats` to `nix/default.nix`
```diff
--- a/nix/default.nix
+++ b/nix/default.nix
@@ -22,6 +22,7 @@
         qt6.qtbase
         qt6.qtdeclarative
+        qt6.qtimageformats
         qt6.qtshadertools
         qt6.qtsvg
         qt6.qtwayland
```
Fixes all `189` WebP thumbnail failures (`1.77 s` wasted per cold visit) and enables TIFF/TGA/WebP native `QImageReader` support.

---

### P2-8: Viewport-Bound & Cancellable Metadata Extraction (`exiftool`)
**Root cause:** `CFilePaneModel::startMetadataExtraction()` (`cpp/src/fs/file_pane_model.cpp:1528-1559`) feeds **every row in `mVisibleRows`** into `CFileInfoProvider::extractBatch()` (`cpp/src/desktop/file_info_provider.cpp:654-754`), spawning `exiftool` in 200-file chunks without cancelling in-flight `QProcess`es on navigation.
**Fix:**
1. Expose viewport range (`firstVisibleRow`, `lastVisibleRow`) + small prefetch margin (`±30` rows) from `FilePane.qml` to `CFilePaneModel` and only extract metadata for rows intersecting the viewport window.
2. Pass `std::shared_ptr<std::atomic<bool>> cancelled` into `extractBatch()` so navigating away kills the active `exiftool` process within `50 ms` instead of stalling for minutes.
3. Cap `mEntryMeta` to an LRU (e.g. `2,000` entries) and clear promptly on directory change.

---

### P2-9: Avoid Full Rescan on Tab Switch & Asynchronous Cache Eviction
- Cache directory entries per inactive tab (up to a small budget, e.g., 4 tabs × ≤5,000 entries) or refresh lazily via `inotify`, avoiding redundant full scans on `switchTab()`.
- Run `CThumbnailProvider::evictCache()` (`thumbnail_provider.cpp:507-546`) on a low-priority background job only when the thumbnail queue goes idle (instead of synchronously blocking a thumbnail worker on every 256th store).

---

## 3. Calibrated Performance & Memory Acceptance Targets

After applying P0-1 through P1-7, the C++26 build should meet these verified targets on the audit harness (`harness/workload_driver.py` + `harness/recheck_phase1.py`):

| Metric | Current C++26 Baseline (`0d79591`) | Post-Fix Target |
|---|---:|---:|
| **Settled RSS after 1 cycle (headless)** | `220.3–236.8 MB` (`+114–129 MB`) | **`<= 140 MB`** (within `+30–35 MB` of `106 MB` start; `< +15%` above live steady-state) |
| **4-cycle soak settled RSS & slope** | `271.8 MB` (peak `327.4 MB`) | **`<= 150 MB`**, slope **`<= +1.0 MB/cycle`** |
| **Peak transient heap during 12–24 MP PNG burst** | `143.6 MB` (`96 MB` PNGs, 24 MP fail) | **`<= 40 MB`** (`0` 24 MP PNG failures) |
| **Recursive dirs opened on single-click / open / tab switch** | `10 – 2,019` | **`0`** |
| **Video thumbnail throughput (pool = 2)** | `8.5 fps` (`p50 = 229.6 ms`) | **`>= 50 fps`** (`p50 <= 20 ms`, `0` `ffmpegthumbnailer` spawns) |
| **PDF thumbnail throughput (pool = 2)** | `6.4 fps` (`p50 = 326.6 ms`) | **`>= 55 fps` (Qt PDF)** or **`>= 85 fps` (MuPDF)** (`0` `evince-thumbnailer` spawns) |
| **Idle CPU (file view, 45 s)** | `0.0%` (`0` repaints) | **`<= 0.1%`** (`0` repaints, `< 1 wakeup/s`) |
| **Total browsing CPU (1-cycle workload)** | `24.10 s` (Rust `18.07 s`) | **`<= 12.0 s`** (faster than Rust `0.5.1`!) |

---

## 4. Proposed Automated Regression & Soak Tests

Add an opt-in CI/nightly suite (`ctest -L perf` or `nix run .#audit-check`) backed by the scripts in [harness/](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/harness/):
1. **`test_no_recursion_on_click`:** Runs `strace` on single-click `subtree_1k`, double-click `subtree_1k`, and open `Documents/deep-tree`; asserts `dirs_opened_beyond_displayed == 0` and `stat_calls_beyond_depth1 == 0`.
2. **`test_no_external_media_thumbnailer_spawns`:** Opens `Videos` and `Documents/PDFs` under `strace -e execve`; asserts `0` calls to `ffmpegthumbnailer` and `evince-thumbnailer`.
3. **`test_memory_soak_4cycles`:** Runs 4 cycles across media-heavy dirs + 15 s idle settle; asserts `settled_rss_mb <= start_rss_mb + 45 MB` and `cycle_3_rss - cycle_1_rss <= 5 MB`.
4. **`test_idle_zero_cpu`:** Navigates to empty dir, waits 35 s; asserts `idle_avg_cpu_pct <= 0.2%`, `idle_repaints == 0`, and worker threads expired.
