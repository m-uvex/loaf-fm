# Phase 8 Deep Dive — Lazy Loading, Component Lifetime & Memory Management

All runtime measurements below were collected from the **production LTO build** (`soak_and_bench_harness` linked against `build/production/libloaf_backend.a`, except Scenarios S3 and S5 which ran on the fixed harness linked against `build/debug` to eliminate an initial harness method-name typo), under `QT_QPA_PLATFORM=offscreen`, `QT_QUICK_CONTROLS_STYLE=Basic`, and isolated `HOME`/`XDG_*` directories in `/tmp/loaf-review-scratch/`.

---

## 8.1 Heavy-Component & Service Inventory

| Component / Service | File(s) | Created When | Destroyed When | Measured Creation / Delta Cost | Resident Cost (Objects / Threads / FDs / Timers / Textures) | Current Policy | Recommended Policy & Justification |
|---|---|---|---|---|---|---|---|
| **Main `FilePane` (`pane0`)** | `qml/FilePane.qml`, `main.qml:2911` | Startup (eager, even in `--portal`!) | Window close | Included in 397 ms QML load | `CFilePaneModel`, 1 inotify fd + `QSocketNotifier` + 2 `QTimer`s, `CSizeLane` ×2, `midnightTimer` (15s), eager `bookshelfView` | Eager, persistent | **Lazy when `--portal`** (`Loader { active: !NativeBridge.portalOnly }`); wrap `bookshelfView` in `Loader` |
| **Split `FilePane` (`pane1`)** | `qml/FilePane.qml`, `main.qml:2937` | Split view toggled on | 80 ms after split closes | ~35–50 ms | Same as `pane0` while open; returns to `live_CFilePaneModel=1` on close (verified S2) | Lazy + unload-on-hide | **Keep lazy + unload-on-hide** (add cancellation for `startMetadataExtraction`) |
| **`Sidebar`** | `qml/Sidebar.qml`, `main.qml` | Startup (eager) | Window close | Included in startup | `ListView`, parsed `places`/`drives` JS arrays, `expandSettleTimer` | Eager, persistent | Keep eager in GUI mode; **lazy in `--portal`**; replace JS `rebuildEntries` with `SidebarModel` |
| **`PCView`** | `qml/PCView.qml`, `main.qml:3012` | First visit to This PC **or right-click on any sidebar drive (`main.qml:4081`)** | **NEVER** (`pcOpened` latched forever) | Part of S3 +56 MiB / +3,988 QObjects | 1,407L tree, `DriveCard`/`RemoteCard` with **infinite 60fps `UsageBar` shaders**, `MaterialShape`s, 3 internal `Loader`s | Lazy-once, **never unloaded** | **Unload-on-hide** (30–60s timer like `SettingsView`), gate `UsageBar` anim on `visible`, decouple sidebar drive context menu from `pcView` |
| **`SettingsView` + 11 Tabs** | `qml/SettingsView.qml`, `qml/settings/*.qml`, `main.qml:2985` | First open of Settings | 60s after leaving Settings (`main.qml:273`) | Combined with `PCView` in S3: **+3,988 QObjects, +1,619 QQuickItems, +56 MiB RSS** | **`warmTimer` loads all 11 tabs within 2.75s**: `AboutTab` (1s timer, XHR, avatars), `ShareTab` (2s timer), `NetworkTab` (un-gated `RotationAnimation`), `DefaultAppsTab` (`.desktop` + `$PATH` scan + 8 eager `LoafMenu`s), `TextTab` (3 `LoafMenu`s) | Lazy + unload-on-hide, **defeated by `warmTimer`** | **Remove `warmTimer`**; load only active tab (unload inactive tabs after 15–30s); lazy-load `LoafMenu` inside `LoafSelect` |
| **`QuickLook`** | `qml/QuickLook.qml`, `main.qml:372` | Space / preview (`createObject`) | `onClosed` → `destroy()` (verified S3: 0 object leak over 125 cycles) | ~155 QObjects while open | 1024px `Image`, up to 256 KB RichText HTML, 8 always-active resize `Loader`s | Dynamic create/destroy | Keep dynamic create/destroy; replace 8 resize `Loader`s with plain items; use 1 `Loader` for active preview body |
| **`PropertiesDialog`** | `qml/PropertiesDialog.qml`, `main.qml:4201` | On demand | 1.5s after close (verified S3: **-921 QObjects / -409 QQuickItems** freed on unload!) | **~921 QObjects / ~409 QQuickItems** | Eagerly builds **all 5 tabs** + **326L `IconPickerDialog`** + `UsageBar`; launches uncancellable `start_dir_size` & `computeChecksums` | Lazy + unload-on-hide (heavy inside) | Wrap `IconPickerDialog` and non-Overview tabs in single-level `Loader`s (~75% lighter open!); add cancel tokens |
| **`IconPickerDialog`** | `qml/IconPickerDialog.qml`, `PropertiesDialog.qml:143` | **Eagerly on every `PropertiesDialog` open** | With `PropertiesDialog` | ~250 QObjects | `GridView`, swatches; flips `theme.allIconWeights = true` (permanently loads all 6 Phosphor TTFs ~3 MB!) | Eager inside `PropertiesDialog` | **Lazy via `Loader`** inside `PropertiesDialog` (unload 1.5s after close) |
| **`BatchRenameDialog` / `ConflictDialog` / 14 other modals** | `qml/*Dialog.qml`, `main.qml:3699-5625` | On demand via `Loader` | 1.5s–5s after close | Low when closed (0 QObjects) | `LoafDialog`/`LoafMenu` only while open | Lazy + unload-on-hide | **Keep**; extract common `LazyOverlayLoader` |
| **`ShareLinkDialog`** | `qml/ShareLinkDialog.qml`, `main.qml:4215` | On `share_link_ready` | **NEVER** (missing unload timer) | ~120 QObjects | `MaterialShape`, `QrCodeView`, timers | Lazy-once, **never unloaded** | **Add 1.5s unload timer** |
| **`OperationsPanel`** | `qml/OperationsPanel.qml`, `main.qml:3027` | **Startup (eager)** | Window close | ~70 QObjects at startup | `MaterialShape`, `CircularProgress` `ShaderEffect`, timers ticking when expanded | Eager (`visible: false`) | **Lazy via `Loader { active: core.busy \|\| opsPanelShowing }`** |
| **`Toast`** | `qml/Toast.qml`, `main.qml:3036` | **Startup (eager)** | Window close | ~35 QObjects | 2 `Timer`s, `Behavior`s | Eager (`visible: false`) | Acceptable eager or lazy |
| **`PickerWindow`** | `qml/PickerWindow.qml`, `main.qml:619` | Portal D-Bus request | `respond()`/`dismiss()` → `destroy()` | Full window + `FilePane` + `Sidebar` | 3 eager `LoafSelect` menus, `searchDebounce` timer | Dynamic create/destroy | Keep dynamic; lazy-load `LoafSelect` menus; disconnect `finished` on close |
| **Shaders (`WavyUsageBar`, `CircularProgress`, `RoundedImage`)** | `qml/shaders/*.qml`, `qml/components/UsageBar.qml` | With parent item | With parent item | Shader program + FBO (`RoundedImage`) | `UsageBar` co-instantiates flat + wavy; `RoundedImage` `ShaderEffectSource` FBO | Dual-Loader (except `UsageBar`) | Single `Loader` in `UsageBar`; guard on `softwareRendering \|\| lowPower` |
| **`CLoafCore`** | `cpp/src/core/loaf_core.{hpp,cpp}` | Startup (`main.qml:1476`) | Window close | Spawns 2× `gsettings` + bookmark/visit `stat()` | 2 inotify fds (`colors.json`), D-Bus `SettingChanged`, `CUndoStack`, `mActiveShares`, global `QThreadPool` | Eager | Defer `colors.json` watchers unless `accentName === "wallpaper"`; async startup probes; cancel ops in `~CLoafCore()` |
| **`CNativeBridge`** | `cpp/src/desktop/native_bridge.{hpp,cpp}` | Startup (`main.cpp:87`) | **Never deleted** | 3.3 ms (`configureStartup`) | 3 D-Bus services, `kmtpd5` sub, `QMimeDatabase`, `phosphorGlyphCache` (~1,500 entries) | Eager immortal singleton | Parent to `QCoreApplication`; lazy-register portal unless `--portal` |
| **`CThumbnailProvider`** | `cpp/src/desktop/thumbnail_provider.{hpp,cpp}` | Startup (`addImageProvider`) | Engine teardown | Lazy 2-thread pool (+2 threads on S5) | Dedicated `QThreadPool` (≤2 threads, 30s expiry), unbounded `~/.cache/thumbnails` disk cache | Eager provider / lazy pool | Keep lazy pool; fix `static QMimeDatabase` race; cap disk cache |
| **`CDesktopIntegration`** | `cpp/src/desktop/desktop_integration.{hpp,cpp}` | First use (`load_places` at startup) | Process exit | `gAppsCache` lazy on first app lookup | `.desktop` app cache, `gRecentMutex` | Lazy static cache | Add mtime invalidation; move startup bookmark `exists()` off GUI thread |
| **`CDriveManager`** | `cpp/src/desktop/drive_manager.{hpp,cpp}` | Startup async + **15s polling** (`main.qml:1590`) | N/A | `lsblk` subprocess every 15s | Global `QThreadPool` task every 15s | Eager + 15s poll | Wire dead `CDeviceWatcher` and remove 15s polling timer |
| **`CTrashService`** | `cpp/src/fs/trash_service.{hpp,cpp}` | Startup async (`refreshTrashEmpty`) | N/A | Full `list()` scan of all `.trashinfo` | Transient | Eager startup scan | Implement O(1) `isEmpty()` check |
| **`CArchiveService`** | `cpp/src/fs/archive_service.{hpp,cpp}` | On demand | N/A | Zero at startup | `QProcess` on demand | Pure lazy | Keep pure lazy |
| **`CNetworkService`** | `cpp/src/network/network_service.{hpp,cpp}` | Startup profile load + **5m poll** | N/A | Low | `gio list network:///` every 5m | Eager load + 5m poll | Pause 5m timer when hidden / `--portal` |
| **`CShareService`** | `cpp/src/network/share_service.{hpp,cpp}` | On `start_share` | Only on manual `cancel_share` (**leaks on expiry!**) | `QTcpServer` + `cloudflared` + `file.readAll()` RAM spike | Leaked QObject + `mActiveShares` entry after `mExpiryTimer` fires | Lazy, **leaked on expiry** | Stream chunks; connect `shareStopped` → erase + `deleteLater()` |

---

## 8.2 Startup Timeline to First Interactive Frame

Measured via `soak_and_bench_harness` (production LTO build, `QT_QPA_PLATFORM=offscreen`, isolated empty `HOME`, average across 5 runs) + `strace -f -e trace=execve` on `build/production/loaf`:

| Milestone | Elapsed Time (ms) | Delta (ms) | Thread | What Runs |
|---|---:|---:|---|---|
| Process start → `QGuiApplication` constructed | **16.0 – 21.3 ms** | ~18 ms | Main (GUI) | Qt platform init (`offscreen`), fontconfig |
| `CNativeBridge::configureStartup()` | **19.3 – 25.5 ms** | +3.3 ms | Main (GUI) | Translator load, 3 D-Bus service registrations (`Loaf`, `FileManager1`, `Portal`), `kmtpd5` signal sub |
| `QQmlApplicationEngine::load(main.qml)` | **397.0 – 417.7 ms** | **+384 ms** | Main (GUI) | QML tree instantiation (**1,017 QObjects / 392 QQuickItems**): `CLoafCore()` constructor (**spawns 2 synchronous `gsettings` subprocesses** `color-scheme` + `icon-theme` verified by `strace`, `findExecutable("cloudflared")`, synchronous `exists()`/`is_directory()` on bookmarks & 200 visits, 2 inotify fds), `Theme.onCompleted` (~70 settings reads + redundant `reload_wallpaper_colors()` + Phosphor TTF + `phosphor_glyphs.json` parse), eager `Sidebar`, `FilePane` (`pane0`), `OperationsPanel`, `Toast`, plus async `lsblk` & `CTrashService::list()` |
| First rendered frame (`QQuickWindow::frameSwapped`) | **486.3 – 506.1 ms** | +88 ms | GUI + Render | Software/scene-graph first frame upload & paint |
| Baseline RSS / Threads / FDs after startup | — | — | — | **101.9 MiB RSS** (`33.1 MiB` anon, `67.4 MiB` file-backed), **5 threads**, **14–15 fds**, **1,017 QObjects**, **392 QQuickItems** |

**Comparison vs. Rust 0.5.1 (`/run/current-system/sw/bin/loaf`)**:
- Rust 0.5.1 live baseline: **127.6 MiB RSS** (`53.5 MiB` anon, `74.1 MiB` file), **11 threads**, **22 fds**.
- C++26 production live baseline: **101.9 MiB RSS (-20.1%)**, `30.2 MiB` anon **(-43.6%)**, **5 threads (-54.5%)**, **15 fds (-31.8%)**.
- *(Note: Rust 0.5.1 actually loaded the 1k-file CLI dir while C++26 ignored the CLI arg due to `F-BLK-06`; see [perf-results.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/perf-results.md) for the apples-to-apples 1k-file comparison.)*

**Non-First-Frame Work That Must Be Deferred Off Startup**:
1. Both synchronous `gsettings` subprocesses (`theme_engine.cpp:164`, `icon_resolver.cpp:168`) — run async or query portal D-Bus async.
2. Synchronous bookmark `exists()` (`loaf_core.cpp:429`) and 200-entry `frequent()` `is_directory()` (`loaf_core.cpp:585`) — move off GUI thread so offline NFS/SMB mounts cannot hang startup.
3. `findExecutable("cloudflared")` (`loaf_core.cpp:159`) — defer until Share UI opens.
4. `colors.json` inotify watchers (`loaf_core.cpp:166-170`) — defer unless `accentName === "wallpaper"`.
5. `OperationsPanel`, `bookshelfView`, and (in `--portal` mode) `pane0`/`Sidebar`/all 5 background timers.

---

## 8.3 Cache & Memory Bound Inventory

| Cache / Buffer / History | Location | Explicit Bound | Eviction Policy | Verdict |
|---|---|---|---|---|
| **Thumbnail disk cache** (`~/.cache/thumbnails/*`) | `thumbnail_provider.cpp:245-383` | **NONE** | **NONE** | **UNBOUNDED (`F-HI-18`)** |
| **Icon resolution cache (`gIconCache`)** | `icon_resolver.cpp:107,488,517` | **NONE** | **NONE** (caches misses too) | **UNBOUNDED (`F-HI-18`)** |
| **Pane metadata cache (`mEntryMeta`)** | `file_pane_model.hpp:355`, `.cpp:894-918` | **NONE** (full `mVisibleRows`, up to 100k+) | **NEVER cleared** when columns off or dir empty | **UNBOUNDED / STALE (`F-HI-10`, `F-HI-18`)** |
| **Active shares (`mActiveShares`)** | `loaf_core.hpp:339`, `.cpp:1665-1692` | **NONE** | Never erased on auto-expiry (only manual cancel) | **LEAKS ON EXPIRY (`F-HI-18`)** |
| **HTTP Share body buffer (`file.readAll()`)** | `share_service.cpp:177` | **NONE** (full file size on GUI thread) | Freed after send | **UNBOUNDED OOM (`F-BLK-05`)** |
| **Bookshelf JS copy (`bookshelfOthers`)** | `FilePane.qml:106,139` | **NONE** (100% of `item_count` via `JSON.parse`) | Cleared on mode exit | **UNBOUNDED OOM (`F-HI-16`)** |
| **Grouped-grid JS caches (`groupedRows`, `groupedFileToVisual`)** | `FilePane.qml:100-102` | **NONE** (1:1 with `item_count`) | Cleared on mode exit | **UNBOUNDED (`F-HI-16`)** |
| **Custom icons cache (`gCustomIconsCache`)** | `icon_resolver.cpp:225` | **NONE** | Explicit `clear()` only (orphans deleted files) | **UNBOUNDED (Low-Med)** |
| **Throughput graph samples (`mSamples`)** | `throughput_graph_item.hpp:47` | **NONE** (no ring buffer) | Full overwrite | Unbounded (orphaned type) |
| **Qt Quick pixmap cache (`QQuickPixmapCache`)** | Implicit via `Image { cache: true }` | Qt internal default (`QPixmapCache` unconfigured) | Qt internal LRU | Unconfigured |
| **Desktop `.desktop` cache (`gAppsCache`)** | `desktop_integration.cpp:114` | Installed `.desktop` files (~50–500) | Manual `reloadApps()` only | Practically bounded, stale |
| **Icon themes (`gThemesCache`) / `which()` (`gWhichCache`) / Thumbnailers** | `icon_resolver.cpp:104`, `util.cpp:20`, `thumbnail_provider.cpp:99` | System installed count | Process lifetime | Practically bounded |
| **Phosphor glyph map (`phosphorGlyphCache`)** | `native_bridge.cpp:478` | Fixed ~1,500 bundled glyphs | Process lifetime | Bounded |
| **M3 shapes polygon cache (`MaterialShapes::get`)** | `m3shapes/shapes.cpp:381` | 35 enum shapes | Process lifetime (**unsynchronized race!**) | Bounded, **thread-unsafe (`F-HI-19`)** |
| **Visited dirs (`gVisitsCache`)** | `settings_store.cpp:32,243` | **200 entries** | Prunes to top 150 | **BOUNDED (PASS)** |
| **Per-folder view prefs (`viewPrefsManager.dirs`)** | `main.qml:59,174` | **500 dirs** | FIFO oldest key drop | **BOUNDED (PASS)** |
| **Undo / Redo stack (`CUndoStack`)** | `undo_stack.hpp:46` | **100 entries** (entry count only, not path count) | FIFO oldest drop | Bounded by count |
| **Pane nav history (`mBackHistory`/`mForwardHistory`)** | `file_pane_model.cpp:33` | **100 entries** (enforced in `navigateTo` only) | FIFO oldest drop | Partially bounded (`F-MED-01`) |
| **Search results / Recent files** | `file_pane_model.cpp:1049,1123` | **1,000** / **200** entries | Hard cap | **BOUNDED (PASS)** |
| **Pane row vectors (`mAllRows`, `mVisibleRows`)** | `file_pane_model.hpp:351` | Directory entry count | Replaced via `std::move` (frees vector, glibc retains pages) | Vector freed; OS RSS retained (`F-HI-18`) |

---

## 8.4 Scripted Soak Test Results (All 8 Scenarios)

| Scenario | Workload | Baseline → End RSS (Anon) | Peak RSS (Anon) | Threads (Start→End) | FDs (Start→End) | Live `QObject` / `QQuickItem` (Start→End) | Slope / Pass-Fail |
|---|---|---|---|---:|---:|---|---|
| **S1: Dir Navigation** | 1,000 navs across 20 mixed-size dirs (`5.49 s`) | `102.9 → 187.1 MiB` (`33.9 → 117.7 MiB`) | `187.1 MiB` (`117.7 MiB`) | `5 → 5` | `14 → 14` | `1,017 / 392` → `1,017 / 392` | **WARN**: 0 object/fd/thread leak; `+76 MiB` warm-up arena jump in first 250 navs, flat `+0.5 MiB` over final 500 navs (`186.6 → 187.1 MiB`) |
| **S2: Tab & Split Churn** | 200 tab open/close + 50 split-pane toggles (`9.85 s`) | `187.1 → 181.6 MiB` (`117.7 → 112.2 MiB`) | `187.1 MiB` | `5 → 10` | `14 → 19` | `1,017 / 392` → `1,019 / 393`; **`live_CFilePaneModel = 1`** | **PASS (with note)**: Split pane `CFilePaneModel` cleanly destroyed (`= 1`), RSS flat/down; +5 threads/fds are `QThreadPool` workers (expire after 30s idle, verified in S8) |
| **S3: Dialog / Overlay Churn** | 500 open/close cycles (`QuickLook`, `PropertiesDialog`, `SettingsView`, `PCView`) + 2.5s cooldown (`11.57 s`) | `103.5 → 159.5 MiB` (`34.0 → 85.1 MiB`) | `159.5 MiB` (`85.1 MiB`) | `5 → 9` | `14 → 20` | `1,017 / 392` → **`5,005 / 2,011`** (`+3,988 / +1,619`!) | **FAIL (`F-HI-17`)**: `QuickLook` & `PropertiesDialog` (-921 QObjects after 1.5s) unload cleanly, but never-unloaded `PCView` + `SettingsView`'s `warmTimer` permanently retain **+3,988 QObjects / +1,619 QQuickItems / +56 MiB** |
| **S4: 100k Dir Open & Scroll** | Open 100k files (`719.5 ms`), 50× top-to-bottom scroll (`252 ms`), nav away to empty dir | `224.5 → 308.1 MiB` (`151.0 → 234.5 MiB`) | `308.2 MiB` (`234.6 MiB`) | `10 → 10` | `21 → 21` | `24,382 → 24,382` (flat during S4) | **FAIL on release (`F-HI-18`)**: Zero growth during 50× scroll, fast `252 ms`, **but +83.6 MiB anon RSS only dropped by 56 KB** after navigating to an empty dir |
| **S5: Thumbnail Churn** | 5,000 requests across 500 PNGs (alternating 50% cancel, `15.72 s`) | `103.7 → 114.1 MiB` (`34.0 → 41.1 MiB`) | `114.1 MiB` | `5 → 7` | `14 → 18` | `1,017 / 392` → `1,017 / 392` | **PASS**: All 5,000 finished (`remaining=0`), bounded +2 pool threads, 0 object leak, `+7.1 MiB` anon RSS; disk cache remains unbounded (`F-HI-18`) |
| **S6: Start & Cancel Ops** | 500× copy cancel + 500× search cancel + 50× archive cancel (`364 ms`) | `103.2 → 103.4 MiB` (`33.9 → 33.9 MiB`) | `103.4 MiB` | `5 → 5` | `14 → 14` | `1,017 / 392` → `1,017 / 392` | **PASS**: `copy_leftovers=0`, `archive_leftovers=0`, `+128 KB` RSS |
| **S7: inotify 10k Burst** | Create 10,000 files + delete 10,000 files while displayed (`2.18 s`) | `103.9 → 116.7 MiB` (`34.2 → 46.8 MiB`) | `116.7 MiB` | `5 → 5` | `14 → 14` | `1,017 / 392` → `1,017 / 392`; `peak=10000`, `end=0` | **WARN**: Clean event convergence & 0 object/fd leak, `+12.5 MiB` anon RSS retained by glibc allocator |
| **S8: 3-Min Idle Soak** | 90s visible + 90s hidden (`180 s`, sampled every 15s) | `103.3 → 103.6 MiB` (`34.0 → 34.1 MiB`) | `103.6 MiB` | `5 → 4` | `14 → 13` | `1,017 / 392` → `1,017 / 392` | **WARN**: `QThreadPool` thread expired at 30s (`5→4`), 0 CPU ticks hidden (`+2` ticks / 20 ms over 90s visible), **but monotonic `+4–8 KB / 15s` (`+100 KB / 180s` ≈ `33 KB/min`) RSS trickle** from 5s/15s polling timers |

### LeakSanitizer & Destructor Traces
- **23/23 Qt Tests under ASan + UBSan + LSan (`ASAN_OPTIONS=detect_leaks=1`)**: **0 leaks, 0 ASan/UBSan errors** (`8.94 s`).
- **Headless app exit under LSan (`LOAF_AUTOCLOSE=1 build/asan/loaf --new-window /tmp`)**: **295 bytes in 3 allocations**, all inside third-party `libfontconfig` (`FcInitLoadConfigAndFonts` called by `QFontDatabase::addApplicationFont`). Zero Loaf direct leaks reported (note: `CNativeBridge` static singleton stays reachable via function-local `static` pointer).
- **Verified Lifetime & Teardown Defects from Code Traces**:
  1. `CFolderWatcher` / `CDeviceWatcher`: `mInotifyFd` closes before `~QObject()` destroys `mNotifier` (`F-HI-04`).
  2. `CLoafCore::~CLoafCore() = default;` never cancels active ops; `main.cpp` never calls `QThreadPool::globalInstance()->waitForDone()` (`F-HI-03`).
  3. 24 cross-thread `QPointer` dereferences in `QtConcurrent::run` (`F-BLK-04`).
  4. `CShareService` children parented to `CLoafCore` leak when `mExpiryTimer` fires (`F-HI-18`).
  5. Closing a file tab when the surviving tab is PC/Settings retains `pane0`'s old directory & watch (`F-MED-09`).

---

## 8.5 Target Lazy-Loading & Memory Recommendations (Ordered by Impact)

1. **Fix `PCView` & `SettingsView` retention (`F-HI-17`)** → Saves **~56 MiB RSS**, **~4,000 QObjects**, and eliminates background 60fps `UsageBar` shader ticks:
   - Wrap `PCView` in an unload-on-hide `Loader` (30–60s delay); decouple sidebar drive context menus from `pcView`.
   - Delete `SettingsView`'s `warmTimer`; load only the active tab; gate all animations (`UsageBar`, `NetworkTab`, `OperationsPanel`) on `visible`.
2. **Eliminate 100k-dir JS JSON/Repeater paths (`F-HI-16`)** → Prevents OOM/multi-second freeze on large directories:
   - Replace `FilePane.qml:139` (`items_json_slice(0, item_count)`) + `Flow { Repeater }` and Grouped Grid's per-row `JSON.parse` + `Repeater` with C++ `QAbstractListModel` projections and C++ selection state.
3. **Add `malloc_trim(0)` & explicit cache bounds (`F-HI-18`)** → Reclaims **~80+ MiB** when leaving large directories and prevents unbounded disk/RAM growth:
   - Call `malloc_trim(0)` (glibc) after navigating out of >5k-entry directories or minimizing; cap `~/.cache/thumbnails/` (e.g., 256 MiB LRU), `gIconCache` (2,048 entries), clear `mEntryMeta` on nav, and delete expired `CShareService`s on `shareStopped`.
4. **Defer startup blocking work & `--portal` chrome (`F-HI-12`, `F-MED-08`)** → Cuts ~150–250 ms off startup and eliminates offline-mount startup hangs:
   - Move `gsettings` ×2, bookmark `exists()`, and 200-visit `is_directory()` off the GUI thread; lazy-load `pane0`/`Sidebar` when `portalOnly === true`; replace 15s drive polling with `CDeviceWatcher`.
5. **Convert remaining eager heavy widgets to single-level declarative `Loader`s (`F-MED-08`)**:
   - `FilePane.qml`'s `bookshelfView`, `OperationsPanel`, `PropertiesDialog`'s `IconPickerDialog` + 4 non-Overview tabs, `LoafSelect`'s `LoafMenu`, and add a 1.5s unload timer to `shareDialogLoader`.
