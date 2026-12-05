# Ordered Fix Plan (PR-Sized Work Packages)

Work packages are strictly ordered by risk priority: **Blockers (Data Loss, Security, Crashes, Core Regressions, CI/Packaging) → Lifetime, Concurrency & Unbounded Memory → Lazy Loading & Startup → Parity & Test Hardening → QML Decomposition & AOT → C++ Maintainability & Cleanup**.

---

## Tier 1 — Release Blockers (Must Land First)

### WP-01: Data-Loss & Crash Hotfixes in Core File Ops & Undo (`Effort: S — 0.5–1 day`)
- **Fixes**: `F-BLK-01`, `F-BLK-02`, `F-BLK-03`, `F-BLK-12` (paste-as-link), `F-HI-08`, `F-HI-09`, `F-HI-11`
- **Dependencies**: None
- **Scope**:
  - `file_operation_runner.cpp`: Guard `removeTree(dst)` so `EEXIST` never deletes pre-existing targets; support `S_ISFIFO` and return `Unsupported` for sockets/devices before `removeTree(src)`; add `O_NOFOLLOW`, checked `::close()`, `renameNoReplace` in `movePath()`, full `outer` canonicalization in `isInside()`, post-order read-only dir permissions; use `create_symlink()` when `!exists` in `CLoafCore::transfer("link")`.
  - `undo_stack.cpp` + `loaf_core.cpp`: Guard empty `undo()`/`redo()` before calling `CUndoStack`, remove crashing `contract_assert`s, move undo/redo off the GUI thread, trash `SUndoCopy` targets instead of permanent `removeTree`, use `batchRenamePairs` for cyclic renames, and preserve unexecuted items on partial failure.
  - `trash_service.cpp`: Unlink `.trashinfo` on write error, use `renameNoReplace`, delete `.trashinfo` only per deleted file, use lexical `strip_prefix` for external symlinks, enforce `0700`, reject `%00`.
  - Add regression unit tests (including killing mutation M3).

### WP-02: Critical Security Fixes (P2P Share, Archives, Portal D-Bus, Settings Permissions, Custom Icons) (`Effort: M — 2–3 days`)
- **Fixes**: `F-BLK-05`, `F-HI-05`, `F-HI-06`, `F-HI-07`, `F-HI-20`
- **Dependencies**: None
- **Scope**:
  - `share_service.cpp` + `loaf_core.cpp`: Buffered HTTP request parser with max header limit, constant-time password check + browser login/capability token, RFC 5987 header sanitization, `S_ISREG` + 64 KiB chunked streaming via `bytesWritten`, sliding 60s rate limit, `PR_SET_PDEATHSIG` on `cloudflared`, wire `shareUrlChanged`/`shareStopped`, fix `share_links_json` `{kind,label,url,qr}` contract, stop storing `sharePassword` in `config.json`.
  - `archive_service.cpp` + `loaf_core.cpp`: Reject absolute/`..` paths in `extractMember()`, add `--force-local --no-same-owner --no-same-permissions` to `tar`, audit extracted symlinks, cap uncompressed size & stdout, kill `-proc.processId()`, fix `.zip_encrypted` extension & `NeedPassword` → `password_required`.
  - `portal_service.cpp`: Strict `/org/freedesktop/portal/desktop/request/...` validation + `UnregisterNode`, reject `%00`, fix `file://` double-encoding.
  - `util.cpp` (`writeAtomic`): `O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC` with mode `0600` + `fsync(fd)` + checked `close()` + dir `fsync`.
  - `icon_resolver.cpp`, `desktop_integration.cpp`, `self_update_service.cpp`, `thumbnail_provider.cpp`, `network_service.cpp`, `mtp_service.cpp`: Canonical containment check in `CCustomIconStore`, symlink-loop guard in `scanAppDir()`, strip `\r\n` in bookmarks, `curl --proto =https --tlsv1.2 --`, `QImageReader::setAllocationLimit(64)`, validate `buildUri()` hosts, reject `.`/`..` in `sanitizeFilename()`.

### WP-03: Desktop Integration & Input Parity Blockers (CLI, Font 1.6×, Portal Filter, `FileManager1`, `WheelEventFilter`, Admin Mode) (`Effort: M — 2 days`)
- **Fixes**: `F-BLK-06`, `F-BLK-07`, `F-BLK-08`, `F-BLK-09`, `F-BLK-12`, `F-HI-14`, `F-HI-15`
- **Dependencies**: None
- **Scope**:
  - `native_bridge.cpp` + `main.qml`: Fix `takePendingOpen()` contract (`QStringList` or update `main.qml:1254`), split `startupMode` from `--new-window`, honor `--class`, restore `setApplicationFont(family, int weight)` (fixes 1.6× font bug!), decode `file://` URIs in `FileManager1`/`Open` on separate host QObjects, queue rapid `queueOpen()` calls in FIFO list, set `setQuitOnLastWindowClosed(false)` & check `registerService()` in `--portal` mode, restore X11 `fromWinId()` transient parenting, port `WheelEventFilter` & drag-button tracking.
  - `file_pane_model.cpp` + `FilePane.qml`: Parse `[["glob",...],["mime",...]]` in `set_picker_rules()` and wire `CMimeFilterMatcher`; use `CCustomIconStore::spec()` in `CustomIconRole`; fix `FilePane.qml:2585` (`modelData`) & `:2599` (Type column contrast).
  - `loaf_core.cpp` + `core_helpers.cpp`: Fix `open_as_admin()` to call `buildAdminSnapshot()`, read `importedAdminSnapshot()`, forward Wayland/X11 env + `--`; restore Rust 0.5.1 config keys (`placesConfig`, `pcName`, `smbProfiles` migration, `file://` clipboard MIME).

### WP-04: Unbreak CI, Build Architecture & Packaging (`Effort: M — 2 days`)
- **Fixes**: `F-BLK-10`, `F-BLK-11`, `F-MED-11`, `F-MED-14`, `F-MED-15`, `F-LOW-04`, `F-NIT-02`
- **Dependencies**: None (QML lint enforcement completes in WP-11)
- **Scope**:
  - Rename shadowed `d` in `throughput_graph_item.cpp:53` (fixes `-Werror`).
  - Split CMake targets into `loaf_core_lib` (pure C++ linked by all 23 unit tests) and `loaf_qml_module` (62 QML AOT `.cpp` files linked only by `loaf`) — cuts test/ASan/TSan build times by >80%.
  - Fix `CMakeLists.txt:427` D-Bus `.service` install path so `cmake --install --prefix /usr` writes `/usr/bin/loaf`; remove unused `Qt6::Svg` link & unused PCH headers; apply `loaf_compile_options` to `m3shapes_lib`.
  - Fix `install.sh` (`--system`, remove Cargo fallback, fix ANSI `;`), `packaging/assets/loaf-run:4`, `ci.yml:19` (`actions/checkout@v4`), `flake.nix` (Linux-only systems + `checks`), Flatpak manifest, undeclared runtime deps, and purge Rust/Cargo remnants (`scripts/dev-loaf`, `tests/check-*.py`, `THIRD-PARTY-LICENSES.md`, `translations/*.ts`, `resolveRustMessage`).

---

## Tier 2 — Concurrency, Lifetime & Unbounded Memory

### WP-05: Concurrency, Exception Safety, Shutdown & Watcher Lifetime (`Effort: M — 2–3 days`)
- **Fixes**: `F-BLK-04`, `F-HI-01`, `F-HI-02`, `F-HI-03`, `F-HI-04`, `F-MED-03`, `F-MED-04`, `F-MED-05`, `F-NIT-03`
- **Dependencies**: WP-01
- **Scope**:
  - Replace all 24 cross-thread `QPointer` `QtConcurrent::run` callbacks with GUI-owned `QFutureWatcher` or safe dispatcher.
  - Eliminate throwing `std::filesystem` calls (`it.increment(ec)` + RAII `inFlight` reset in `CSizeLane`).
  - Fix `static QMimeDatabase` race & permanent `gShutdown` latch in `CThumbnailProvider`; fix `test_size_totals.cpp:179-188` TSan race.
  - Separate interactive vs. bulk `QThreadPool`s; cancel active ops in `~CLoafCore()`; call `waitForDone()` before `main()` exits; parent `CNativeBridge` to `QCoreApplication` and use `QPointer<QQmlApplicationEngine>`.
  - Fix `CFolderWatcher`/`CDeviceWatcher` `delete mNotifier` before closing `mInotifyFd`, handle `IN_Q_OVERFLOW` & `IN_IGNORED`, fix `forceOverdue`, wire `CDeviceWatcher` into `CLoafCore` (and add test killing mutation M5).
  - Serialize `CSettingsStore` disk writes with backup on corrupt JSON; fix numeric UB casts (`F-MED-04`) and cancel signal hygiene (`F-MED-03`).

### WP-06: Bounded Memory, Heap Release & 100k-Dir Virtualization (`Effort: M — 2–3 days`)
- **Fixes**: `F-HI-10`, `F-HI-16`, `F-HI-18`, `F-MED-09`, `F-LOW-07`
- **Dependencies**: WP-05
- **Scope**:
  - Replace `fnmatchGlob` exponential recursion with iterative matcher; add generation guard & nav clear to `startMetadataExtraction()` / `mEntryMeta`.
  - Move `FilePane` selection set, grouped-grid row projection, and bookshelf partitioning into C++ `QAbstractListModel`s — eliminating `JSON.parse(items_json_slice(0, item_count))` and unvirtualized `Flow { Repeater }` on 100k dirs.
  - Add glibc `malloc_trim(0)` when navigating away from >5k-entry directories or hiding the window; bound `~/.cache/thumbnails/` (LRU/256 MiB) and `gIconCache` (LRU/2,048); erase & `deleteLater()` expired `CShareService`s; clear `pane0` when switching to PC/Settings on tab close (`main.qml:882`); pre-populate custom icons during scan to remove `stat()` from `data()`.

---

## Tier 3 — Lazy Loading, Startup & Rendering

### WP-07: Startup Deferral, Lazy Loading & Background Animation Fixes (`Effort: M — 1.5–2 days`)
- **Fixes**: `F-HI-12`, `F-HI-17`, `F-MED-08`, `F-MED-18`
- **Dependencies**: WP-05 (for `CDeviceWatcher`)
- **Scope**:
  - Move `CLoafCore()` startup `gsettings` ×2, bookmark `exists()`, 200-visit `is_directory()`, `cloudflared` lookup, `quickLook()`, `setPermissions()`, `gioSetIcon`, `create_from_template()`, and `CSearchService::excludedDevices()` (`/proc/self/mountinfo`) off the GUI thread.
  - Unload `PCView` 30–60s after hide and decouple sidebar drive context menus from `pcView`; remove `SettingsView`'s `warmTimer`; gate `UsageBar`, `NetworkTab`, and `OperationsPanel` animations on `visible`; replace 15s drive polling with `CDeviceWatcher` and pause 5s/5m timers when hidden or `--portal`.
  - Wrap `bookshelfView`, `OperationsPanel`, `IconPickerDialog` inside `PropertiesDialog`, `PropertiesDialog` tabs, `LoafSelect`'s `LoafMenu`, `UsageBar`'s shader/flat variants, and `--portal` main chrome in single-level `Loader`s; add 1.5s unload timer to `shareDialogLoader`.
  - Fix `FileGridCard` `onPooled` `renameDelay.stop()` and add explicit `sourceSize` on `GameLaunchCarousel` & `AboutTab` avatars.

### WP-08: Shader, Scene-Graph & Accessibility Fixes (`Effort: S — 1–2 days`)
- **Fixes**: `F-HI-19`, `F-HI-21` (a11y), `F-LOW-01`, `F-LOW-02`, `F-LOW-06`
- **Dependencies**: None
- **Scope**:
  - Premultiply alpha in `circular_progress.frag:40`; call `scheduleUpdate()` in `RoundedImage` on resize/source change; gate shader wrappers on `GraphicsInfo.api === GraphicsInfo.Software || theme.lowPower` (decoupled from `reduceMotion`); add `dpr` AA scaling.
  - Override `geometryChange()` in `CQrCodeItem`, `CSelectionOverlayItem`, `CThroughputGraphItem`; protect `MaterialShapes::get()` with a mutex; reuse `QSGGeometry` via `allocate()`; remove 4 orphaned `.frag` shaders, `LoafCard.qml`, `ThroughputGraph`, `SideRoundedRect.qml`, and ~90L dead Canvas JS in `FilePane.qml`.
  - Add `activeFocusOnTab`, `Keys` handlers, focus rings, `Accessible` roles, and dynamic `fontScale` heights to `LoafButton`, `LoafSwitch`, `LoafSlider`, `LoafSelect`, `TopIconButton`, `FileGridCard`.

---

## Tier 4 — QML Sub-Module Decomposition & AOT (`Loaf.*`)

### WP-09: `Loaf.Theme` Singletons & Leaf Component Decoupling (`Effort: M — 2–3 days`)
- **Fixes**: `F-MED-10`, `F-MED-13`, `F-HI-21` (foundation)
- **Dependencies**: WP-04
- **Scope**: Extract C++ `QML_SINGLETON`s (`AppSettings`, `KeymapRegistry`, `LoafFormat`, `ThemePalette`) into `Loaf.Theme`; convert `Theme.qml` to ~220L `pragma Singleton QtObject`; remove `settingsView`/`window` coupling from `LoafSegmented`, `LoafSlider`, `LoafTooltip`, `LoafPopup`; extract `LazyOverlayLoader`, `LoafScrollBar`, `ThemedIcon`, `ExpressiveSpinner`, `PopInBehavior`, `PathBar`, `SearchBar`, `SettingsSearch`.

### WP-10: God-Component Splits (`FilePane`, `main`, `PCView`, `PropertiesDialog`, `SettingsView`, `Sidebar`, `PickerWindow`, `QuickLook`) (`Effort: L — 5–7 days`, split into 4–5 incremental PRs)
- **Fixes**: `F-MED-10`, `F-MED-06`, `F-MED-13`
- **Dependencies**: WP-06, WP-07, WP-09
- **Scope**: Execute `WP-QML-3` through `WP-QML-6` from [qml-decomposition.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/qml-decomposition.md), introducing `Loaf.FilePane`, `Loaf.Dialogs`, `Loaf.Settings`, and `Loaf.App` sub-modules, extracting C++ `TabSessionModel`, `SidebarModel`, `ContextMenuBuilder`, `ViewPrefsStore`, `PickerController`, `ContributorsService`, `QuickLookFormatter`, `BatchRenameModel`, and fixing `openBookshelfMenu` (`main.qml:3346`) & crash-safe debounced session persistence.

### WP-11: Enable `ComponentBehavior: Bound`, Eliminate `var`, Enforce `qmllint` & `qmlformat` in CI (`Effort: M — 2 days`)
- **Fixes**: `F-BLK-10` (`all_qmllint`), `F-HI-21`, `F-MED-13`, `F-NIT-01`
- **Dependencies**: WP-09, WP-10
- **Scope**: Add `pragma ComponentBehavior: Bound` to all QML files, eliminate remaining `property var` and unqualified lookups, re-enable `CompilerWarnings` and `ImportFailure` in `.qmllint.ini`, run `qmlformat -i` across `qml/`, and add `qmlformat` check to `format_check` and CI.

---

## Tier 5 — Remaining Parity, C++ Maintainability & Test Suite Expansion

### WP-12: Remaining Feature Parity & Unwired Services (`Effort: L — 4–6 days`)
- **Fixes**: `F-HI-13`, `F-MED-01`, `F-MED-02`, `F-MED-07`, `F-MED-18`
- **Dependencies**: WP-03, WP-05
- **Scope**: Decide scope and either wire or cleanly retire MTP (`kmtpd5`), Games/Bookshelf, KDE Connect, rclone, Self-Update, full SMB discovery/connect + `secret-tool`, and live `applyLanguage(..., mEngine)` switching (moving `setApplicationLanguage` after `QGuiApplication` in `main.cpp:50`); restore `CFilePaneModel` breadcrumbs/Trash/streaming-search/localized-errors parity, `CFileInfoProvider` `statx`/`QImageReader` metadata, `CDriveManager` `LC_ALL=C`, and `/proc/meminfo` low-power check.

### WP-13: C++ Maintainability, Style Cleanup, Test Hardening & Docs Sync (`Effort: M — 2–3 days`)
- **Fixes**: `F-HI-22`, `F-MED-12`, `F-MED-16`, `F-MED-17`, `F-LOW-03`, `F-LOW-05`
- **Dependencies**: WP-01..WP-12
- **Scope**: Split `CLoafCore` and `CDesktopIntegration` by domain; deduplicate `toLowerCopy`/`trimCopy`/percent-encoding/QR RAII wrapper; fix remaining 10 `<Q*>` includes, 4 `_`-vars, 35 single-line braced `if`s, and header bodies; add unit suites for `CShareService`, `CNativeBridge`, `CThumbnailProvider`, `CUndoStack`, and lifecycle teardown; make all tests hermetic (RAII env guards, no real `$HOME`/sleeps); refresh `README.md`, `CONTRIBUTING.md`, `docs/porting-notes.md`, `docs/perf-benchmark.md`, `TODO.md`, and `metainfo.xml`.
