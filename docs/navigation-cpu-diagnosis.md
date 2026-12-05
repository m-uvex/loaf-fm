# Directory Navigation CPU Spike & UI Lag Diagnosis

## Environment & Measurement Setup

- **Build:** `build/production/loaf` (C++26, GCC 16.2, Qt 6.12.0, LTO, PCH enabled)
- **Session:** Live Wayland / Hyprland (`QT_QPA_PLATFORM=wayland`, hardware-accelerated QRhi OpenGL 4.6 on Mesa Intel HD Graphics 620, threaded render loop, 60 Hz vsync)
- **Data set:** Real user folders (`~/Desktop` 12 entries, `~/Documents` 70 entries, `~/Downloads` 197 entries, `~/` 55 entries, `~/Music` 2 entries, `~/Pictures` 5 entries) using the user's `config.json` (`group_by: "modified"`, `viewPrefsUniversal.sort: "modified"`, `~/` directory override `sort: "name"` inherited by subfolders)
- **Instrumentation:**
  - 20 Hz per-thread `/proc/<pid>/task/*/stat` + `VmRSS` monitor across an automated 12-step navigation and view-mode matrix
  - 100 Hz `ITIMER_PROF` (`SIGPROF`) per-thread stack sampler symbolized with `addr2line`
  - `QSG_RENDER_TIMING=1` and `QSG_INFO=1` scene-graph timing
  - Temporary end-to-end `NAV_TRACE` counters (enumeration, sorting, model signals, grouped rebuilds, delegate creation, thumbnail queueing/cancellation, watcher registrations; removed before final verification)

---

## Measured Root Causes

Baseline profiling showed **no** recursive directory scanning (`CDirectoryScanner::scan` took 0.0–2.9 ms with 1 `fstatat` per entry), **no** sorting bottleneck (`sortShared` took 0.01–1.92 ms), and **no** GPU shader/overdraw bottleneck (`QSG` render p50 = 0 ms, p95 = 2 ms). Instead, four compounding issues caused 158%–316% CPU spikes and 0.76 s–2.56 s UI freezes:

### 1. Stale-Folder Sort Diff & Grouped Model Rebuild Storm (Primary GUI-Thread Cause)

During `CFilePaneModel::navigateTo()`, `updateLocationProperties()` emitted `current_pathChanged()` **before** `startScan(true)` replaced `mRows`. In `qml/main.qml`, `viewPrefs.syncPane()` responded to `current_pathChanged` by calling `set_sort()` / `set_view()` / `set_group()` synchronously while the pane still held the **departed** folder's entries.

- Calling `set_sort()` ran `applyVisibleDiff()` on the old folder, emitting 15–35 separate `rowsRemoved` and `rowsInserted` signals.
- In `qml/filepane/FilePane.qml`, 11 model-signal handlers (`rowsInserted`, `rowsRemoved`, `rowsMoved`, `modelReset`, `dataChanged`, etc.) each synchronously called `updateVisualRows()` → `CGroupedRowsModel::rebuild()` (emitting `beginResetModel`/`endResetModel`) and incremented `groupedVisualRevision`, tearing down and recreating every `Repeater` card row on every single diff hunk.
- Measured on `Downloads (197 items, name) → Documents (70 items, modified)`: **38** synchronous `CGroupedRowsModel::rebuild()` calls (`2,372.5 ms` on GUI thread), **528** `items_slice()` allocations, and **1,012** `FileGridCard` creations for a 70-item folder.
- Measured on `Documents → Music` (**2 items**): **28** rebuilds (`651.5 ms`) and **438** `FileGridCard` creations while leaving `Documents`.

**Why `~/Desktop → ~/Documents` was unaffected:** Both `~/Desktop` and `~/Documents` used `mode: "universal"` (`sort: "modified"`), whereas `~/` had a directory override (`sort: "name"`) inherited by `~/Downloads`, `~/Music`, and `~/Pictures`. Moving between `Desktop` and `Documents` never changed `sort_by`, so `syncPane()` was a no-op and triggered **0** stale diffs.

### 2. Uncancelled Thumbnail Flood & Bloated Disk-Cache PNG Decoding (Primary Worker-Pool Cause)

- Every transient `FileGridCard` created during the 28–38 grouped rebuilds requested thumbnails via `image://thumbnail/...`, and leaving a folder never cancelled pending/in-flight jobs. On `Downloads → Documents`, **889** thumbnail jobs were queued, **889** ran to completion, **0** were cancelled (`3,970 ms` CPU on `Thread (pooled)`).
- Even without a sort change (`Music → Downloads`, 51 cache hits), disk-cached thumbnails consumed `270 ms` on `Thread (pooled)` (peak `295.5%` CPU) because `CThumbnailWork::store()` copied source `QImage` text metadata (`zTXt mxfile` XML from `.drawio.png` files) into cached PNGs, and `QImageReader::read()` (`QPngHandler`) decompressed `zTXt` and ran `QString::simplified_helper()` on every cache hit (`29.2%` of all `Thread (pooled)` `SIGPROF` samples), followed by unconditional `malloc_trim(0)` (`6.2%` of worker samples).

### 3. Synchronous Config/Visit Disk I/O & `colors.json` Watcher Feedback

- `CSettingsStore::recordVisit()` ran synchronously on the GUI thread during `navigateTo()` (blocking 4–9 ms on `fsync`), and `viewPrefs.syncPane()` persisted prefs through `set_view()`/`set_sort()`.
- Writing `visits.json` or `config.json` into `~/.config/loaf/` triggered `mColorsDirWatcher` (watching the whole directory), firing `reloadWallpaperColors()` and re-registering watches on every navigation.

### 4. Unbounded Grouped `ListView` Prefetch Buffer

- `groupedListView` in `FilePane.qml` left `cacheBuffer` at Qt's default (`320 px` / multiple offscreen card rows) instead of bounding offscreen prefetch to one row (`pane.cellH`, `0` in `lowPower`).

---

## Fixes Implemented

1. **Atomic navigation view-pref sync & C++-owned grouped layout (`cpp/src/fs/file_pane_model.{hpp,cpp}`, `qml/main.qml`, `qml/filepane/FilePane.qml`, `qml/filepane/FileGridCard.qml`):**
   - Added `CFilePaneModel::apply_view_prefs(...)` for batched, non-persisting view-preference application from `viewPrefsManager.applyTo()`.
   - Guarded `updateLocationProperties()` inside `navigateTo()` with `mNavigating` so view-pref changes synced during `current_pathChanged` update `mSortSpec`/`mViewMode`/`mShowHidden` without running a stale diff or rebuild on the departed folder; the subsequent `startScan(true)` scans and sorts once with the destination's settings.
   - Moved `CGroupedRowsModel` synchronization into C++ (`set_grouped_layout_metrics()` + `syncGroupedRowsModel()` called once after each diff/reset/view change) with a `CGroupedRowsModel::revision` property; removed all 11 QML model-signal rebuild triggers.
   - Bounded `groupedListView.cacheBuffer` to `theme.lowPower ? 0 : pane.cellH`.
2. **Directory-scoped thumbnail cancellation, fast `libpng` cache reader & bounded 16 MiB LRU (`cpp/src/desktop/thumbnail_provider.{hpp,cpp}`):**
   - Added `CThumbnailProvider::cancelDirectory(std::string_view)` invoked on navigation in `CFilePaneModel::navigateTo()`.
   - Added a fast direct `libpng` cached-PNG reader using `png_set_keep_unknown_chunks(..., PNG_HANDLE_CHUNK_NEVER, "zTXt", 1)` that checks `Thumb::MTime` before pixel decoding.
   - Stripped foreign text metadata when storing cached PNGs so future cache entries stay compact.
   - Added a bounded 16 MiB in-memory decoded thumbnail LRU cache (cleared via `CLoafCore::release_heap()`).
   - Throttled `malloc_trim(0)` to uncached decodes with a 2 s cooldown.
3. **Async visit recording & filtered watcher (`cpp/src/fs/folder_watcher.{hpp,cpp}`, `cpp/src/core/loaf_core.{hpp,cpp}`, `cpp/src/fs/file_pane_model.cpp`):**
   - Dispatched `CSettingsStore::recordVisit()` onto `bulkThreadPool()`.
   - Added optional filename filtering to `CFolderWatcher::watch(dir, filterFilename)` and filtered `CLoafCore` wallpaper color watchers to `colors.json` while avoiding redundant re-registrations.

---

## Before / After Measurements (Live Hyprland, Production Build)

### 12-Step Navigation & View-Mode Matrix (`matrix_prod` vs `matrix_after`)

| Transition (Items, Sort) | Load Wall (Before → After) | Total CPU (Before → After) | Peak Proc CPU % (Before → After) | GUI `loaf` CPU (Before → After) | Worker Pool CPU (Before → After) | RSS MB (Before → After) |
|---|---:|---:|---:|---:|---:|---:|
| `desktop_0` (12, `modified`) | 48 ms → **22 ms** (-54%) | 80 ms → **50 ms** (-38%) | 118.4% → **79.2%** | 50 ms → **30 ms** | 20 ms → **0 ms** | 200.9 → **190.2** |
| `docs_from_desk` (70, `modified→modified`) | 66 ms → **35 ms** (-47%) | 140 ms → **110 ms** (-21%) | 99.1% → **78.4%** | 90 ms → **60 ms** | 0 ms → **0 ms** | 203.9 → **192.6** |
| `music_from_docs` (2, `modified→name`) | 763 ms → **13 ms** (-98.3%) | 920 ms → **60 ms** (-93.5%) | 158.5% → **59.4%** | 760 ms → **20 ms** | 100 ms → **0 ms** | 275.2 → **192.5** |
| `dl_from_music` (197, `name→name`) | 207 ms → **84 ms** (-59.4%) | 560 ms → **190 ms** (-66.1%) | 295.5% → **137.9%** | 220 ms → **100 ms** | 270 ms → **20 ms** | 261.6 → **194.4** |
| `docs_from_dl` (70, `name→modified`) | 2,561 ms → **41 ms** (-98.4%) | 6,430 ms → **110 ms** (-98.3%) | 315.6% → **79.2%** | 2,340 ms → **70 ms** | 3,970 ms → **0 ms** | 373.9 → **197.2** |
| `home_from_docs` (55, `modified→name`) | 1,533 ms → **43 ms** (-97.2%) | 1,780 ms → **100 ms** (-94.4%) | 158.4% → **78.9%** | 840 ms → **60 ms** | 890 ms → **10 ms** | 341.4 → **196.9** |
| `docs_ungrp` (70, ungrouped grid) | 77 ms → **23 ms** (-70.1%) | 170 ms → **90 ms** (-47.1%) | 118.4% → **79.1%** | 70 ms → **60 ms** | 60 ms → **0 ms** | 305.0 → **206.0** |
| `dl_ungrp` (197, ungrouped grid) | 176 ms → **48 ms** (-72.7%) | 270 ms → **130 ms** (-51.9%) | 171.0% → **138.5%** | 90 ms → **60 ms** | 150 ms → **20 ms** | 305.1 → **204.9** |
| `docs_list` (70, list view) | 81 ms → **34 ms** (-58.0%) | 170 ms → **100 ms** (-41.2%) | 198.0% → **118.8%** | 80 ms → **60 ms** | 50 ms → **0 ms** | 303.4 → **204.6** |
| `dl_list` (197, list view) | 56 ms → **34 ms** (-39.3%) | 130 ms → **70 ms** (-46.2%) | 99.0% → **99.1%** | 60 ms → **50 ms** | 40 ms → **0 ms** | 302.3 → **204.0** |

### 7-Step `SIGPROF` Profile (`sigprof_prod2` vs `sigprof_after`)

| Metric | Before | After | Delta |
|---|---:|---:|---:|
| Total `SIGPROF` samples (incl. startup) | 375 | **176** | -53.1% |
| GUI thread `loaf` samples | 226 | **96** | -57.5% |
| `QQmlIncubatorPrivate::incubate` samples | 76 | **16** | -78.9% |
| `QQuickRepeaterPrivate::requestItems` samples | 39 | **0** | -100% |
| Worker `Thread (pooled)` samples | 65 | **6** | -90.8% |
| `QString::simplified_helper` (`zTXt` parsing) samples | 19 | **0** | -100% |
| `downloads_1` (`Documents → Downloads`) load wall / CPU | 1,194 ms / 1,350 ms | **68 ms / 160 ms** | -94.3% / -88.1% |
| `downloads_2` (warm revisit to `Downloads`) worker CPU / peak % | 280 ms / 311.0% | **0 ms / 95.9%** | -100% / -69.2% |

### Scene-Graph Frame Timing (`QSG_RENDER_TIMING=1`) & Memory Sanity

- **During all 12 navigations (post-startup):** `0` frames exceeded `sync = 4 ms` (p50 `sync` = 0 ms, p95 `sync` = 1 ms; p50 `render` = 0 ms, p95 `render` = 2 ms; steady 60 Hz vsync). The only `sync > 5 ms` frames occurred during initial window creation prior to the first navigation.
- **Memory (RSS):** Peak RSS across the 12-step matrix **decreased by 176.7 MB** (`373.9 MB → 197.2 MB`, flat at `190–206 MB`) because transient QML delegate/image churn during grouped rebuild storms was eliminated, more than offsetting the bounded 16 MiB thumbnail LRU cache.

---

## Regression Tests Added

All 25/25 unit test suites (`ctest --preset debug`) and `format_check` / `qml_format_check` pass, including new tests:

- `CFilePaneModelTest::navigationSortSyncAvoidsStaleDiffAndGroupedRebuildStorm` (`cpp/tests/test_file_pane_model.cpp`)
- `CFilePaneModelTest::interactiveSortChangeRebuildsGroupedModelOnce` (`cpp/tests/test_file_pane_model.cpp`)
- `CThumbnailRenderersTest::thumbnailProviderMemoryCacheStripsForeignMetadataAndCancelsDirectory` (`cpp/tests/test_thumbnail_renderers.cpp`)
- `CFolderWatcherTest::filenameFilterIgnoresSiblingFiles` (`cpp/tests/test_folder_watcher.cpp`)

---

## Remaining Risks

- **First cold visit to very large uncached media folders (e.g. hundreds of raw videos/PDFs never thumbnailed before):** `CThumbnailProvider` caps its worker pool at 2 threads and cancels jobs on navigation, so the GUI thread stays responsive, but initial thumbnail generation for visible items still consumes background CPU proportional to FFmpeg/MuPDF decode cost.
- **Grouped grid delegate instantiation on initial render of a folder:** Qt Quick still instantiates visible `Repeater` cards for the newly loaded grouped rows (~60–100 ms GUI CPU on 197-item `Downloads`), since `ListView.reuseItems` reuses row wrappers while `Repeater` inside each row binds to the new `items_slice` length. Converting grouped card rows to fixed-slot pooled card items would further trim GUI CPU on very wide windows if ever needed.
- **Disk-cached PNGs with `Thumb::MTime` stored in `zTXt` rather than `tEXt`:** Handled cleanly via `QImageReader` fallback, though slightly slower than the direct `libpng` fast path; newly written thumbnails from Loaf always write `tEXt` without foreign metadata.
