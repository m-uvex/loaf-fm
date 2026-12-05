# Phase 1 — SRP Audit & Extraction Plan

This document audits every oversized C++ and QML file in `loaf-fm` for Single Responsibility Principle (SRP) violations and defines a behavior-preserving, dependency-ordered extraction plan.

> **Build-system note:** The repository is **CMake-only** (`CMakeLists.txt` + `CMakePresets.json`, no Meson). All build-system updates below target `CMakeLists.txt`, `cpp/pch/loaf_pch.hpp`, and `cpp/tests/CMakeLists.txt`.

---

## Architecture & Ground-Rule Flags Requiring Alignment Before Phase 3

Before executing Phase 3, two cross-cutting architectural findings surfaced during the audit that affect multiple extractions:

1. **Multi-threaded `QThreadPool`s currently exist in the codebase** (contradicting the ground rule *"Async stays on a single shared worker thread"*):
   - `interactiveThreadPool()` (`cpp/src/core/util.cpp:303-316`): `QThreadPool` with 2–6 threads (used by `CLoafCore`, `CFilePaneModel`, `CCustomIconStore`).
   - `bulkThreadPool()` (`cpp/src/core/util.cpp:318-331`): `QThreadPool` with 2–4 threads (used by `CLoafCore`, `CFilePaneModel`, `CSizeLane`, `CNativeBridge`, `CThumbnailProvider`).
   - `CThumbnailProvider::mPool` (`cpp/src/desktop/thumbnail_provider.hpp:58`): private 3rd `QThreadPool` with 1–2 threads (not even registered in `shutdownThreadPools()`).
   - **Recommendation:** During Phase 3, **never** introduce any new `QThreadPool` or parallel algorithm; first eliminate the private `CThumbnailProvider::mPool` (consolidating into `bulkThreadPool()`), and confirm whether you want a dedicated commit to replace both `QThreadPool`s in `util.cpp` with a single shared `CWorkerThread` (`std::jthread` + priority queue, so interactive scans are never starved by 10–15s FFmpeg/MuPDF/external-thumbnailer jobs).
2. **Existing QML `window` / `core` / `theme` / `dragManager` / `dragProxy` / `tooltip` dynamic scope coupling:**
   - Child components (`FilePane.qml`, `Sidebar.qml`, `PCView.qml`, `PropertiesDialog.qml`, `AppearanceTab.qml`) reach up into `main.qml`'s file-scoped IDs via unqualified lookup. Every QML extraction below explicitly preserves these contracts (or introduces clean facade methods/aliases on `window`) so zero runtime `ReferenceError`s or QML API breaks occur.

---

## Executive Summary of Decisions

### C++ Files (`cpp/src/`)

| File | Current LOC | Verdict | Proposed New Units | Risk |
|---|---:|---|---|---|
| `fs/file_pane_model.{hpp,cpp}` | 486 + 2,086 | **Split (7 units)** | `archive_entries`, `grouped_rows_model`, `pane_location` (+ `CPaneHistory`), `pane_selection`, `picker_filter`, `entry_serializer`, `pane_data_loader` | Low–Med |
| `core/loaf_core.{hpp,cpp}` | 350 + 2,084 | **Split (8 units)** | `operation_tracker`, `share_controller`, `drive_controller`, `appearance_controller`, `app_launch_service`, `network_controller`, `places_controller`, `file_operations_controller` | Medium |
| `desktop/desktop_integration.{hpp,cpp}` | 142 + 1,460 | **Split (5 units)** | `xdg_collections_store`, `xdg_user_dirs`, `desktop_app_registry`, `desktop_launcher`, `terminal_resolver` (+ thin facade) | Low |
| `desktop/thumbnail_provider.{hpp,cpp}` | 62 + 1,083 | **Split (4 units)** | `thumbnail_memory_cache`, `thumbnail_png_codec`, `external_thumbnailer_runner`, `thumbnail_disk_cache` | Medium |
| `fs/directory_scanner.{hpp,cpp}` | 157 + 950 | **Split (5 units)** | `file_entry.hpp`, `list_diff.hpp`, `file_classifier`, `file_filter` (unifies `fnmatchGlob`), `file_sorter` | Low |
| `desktop/portal_service.{hpp,cpp}` | 172 + 930 | **Split (3 units)** | `portal_filter`, `portal_request_normalizer`, `portal_dbus_codec` | Low |
| `network/network_service.{hpp,cpp}` | 108 + 809 | **Split (2 units)** | `smb_discovery`, `network_keyring` | Low |
| `desktop/native_bridge.{hpp,cpp}` | 145 + 797 | **Split (3 units)** | `input_event_filter`, `clipboard_service`, `app_dbus_service` | Low–Med |
| `desktop/file_info_provider.{hpp,cpp}` | 71 + 793 | **Split (2 units)** | `metadata_extractor`, `quick_look_provider` | Low |
| `desktop/icon_resolver.{hpp,cpp}` | 63 + 790 | **Split (1 unit)** | `custom_icon_store` (plus internal cache encapsulation in `icon_resolver`) | Low |
| `fs/archive_service.{hpp,cpp}` | 55 + 630 | **Keep cohesive** | Internal helper deduplication only | Low |
| `network/mtp_service.{hpp,cpp}` | 70 + 602 | **Keep cohesive** | Internal D-Bus helper deduplication only | Low |
| `fs/trash_service.{hpp,cpp}` | 47 + 565 | **Keep Trash; extract shared util** | Move `unescapeMount`/`isVirtualFs`/`isRemoteFs`/`percentEncode` into `core/mount_uri_util` (or `core/util`) with forwarding stubs | Low |
| `desktop/drive_manager.{hpp,cpp}` | 61 + 551 | **Keep cohesive** | Internal `walkBlock` helper cleanup only | Low |
| `core/settings_store.{hpp,cpp}` | 51 + 487 | **Optional targeted split (2 units)** | `admin_snapshot` (>53% of file) & `visit_tracker` (separate mutex/file); keep `CSettingsStore` forwarding stubs | Low |
| `desktop/theme_engine.{hpp,cpp}` | 39 + 487 | **Keep cohesive** | Internal `SPaletteScheme` helper cleanup only | Low |
| *Bonus small splits discovered:* `ui/loaf_format` (332), `network/share_service` + `graphics/qr_code_item` | 332 / 427 + 222 | **Targeted split** | `ui/quick_look_formatter`, `graphics/qr_encoder`, `graphics/sg_geometry_util.hpp` | Low |

### QML Files (`qml/`)

| File | Current LOC | Proposed QML Components | Proposed C++ Controllers / Models | Risk |
|---|---:|---|---|---|
| `qml/main.qml` | 7,166 | 14 components (`SymlinkDialog`, `CustomizeSidebarDialog`, `CustomizeContextMenuDialog`, `MainTextPrompts`, `ViewOptionsMenu`, `SearchSettingsMenu`, `ContextMenuHost`, `PathBar`, `SearchBar`, `TopToolbar`, `TabStrip`, `WorkspaceStage`, `DragCoordinator`, `GlobalShortcuts`, `OverlayHost`) + convert 23 manual Loaders to `LazyOverlayLoader` | `CViewPrefsController`, `CSessionController`, `CContextMenuController`, drop/URI helpers on `CNativeBridge` | Medium |
| `qml/filepane/FilePane.qml` | 2,698 | 10 components (`ColumnPickerDialog`, `FilePaneHeader`, `FilePaneEmptyState`, `FileListHeader`, `FileListRow`, `RubberBandArea`, `FileGridView`, `FileGroupedGridView`, `FileListView`, `FilePaneSelectionOverlay`) | Connected-selection geometry in `CSelectionOverlayItem`/`CFilePaneModel`, `CListColumnsController`, `CNativeBridge::urlsToPaths`, `CLoafFormat::formatCountWithSize` | High |
| `qml/app/PCView.qml` | 1,459 | 5 components (`PcHeroHeader`, `PcCustomizePanel`, `PcPlacesSection`, `PcFrequentSection`, `PcNetworkSection`) + dynamic section `Loader` + 3 `LazyOverlayLoader`s | `CPcDashboardController` | Low–Med |
| `qml/dialogs/PropertiesDialog.qml` | 1,360 | 9 components (`PropertiesInfoRow`, `PropertiesStatTile`, `PropertiesHeroCard` + 6 tab views) + `LazyOverlayLoader` for `IconPickerDialog` | `CPropertiesController`, `CLoafFormat::absoluteTime` | Low |
| `qml/app/Sidebar.qml` | 1,152 | 4 components (`SidebarResizeHandle`, `SidebarHeaderToggle`, `SidebarSectionDivider`, `SidebarRailButton`) + `Loader` delegate | `CSidebarModel` (`QAbstractListModel`) | Medium |
| `qml/app/PickerWindow.qml` | 1,035 | 4 components (shared `Loaf.Components/PathBar`, `PickerSearchBox`, `PickerFooter`, `PickerOverwriteDialog` via `LazyOverlayLoader`) | `CPickerController` | Low–Med |
| `qml/theme/Theme.qml` | 938 | Keep `Theme.qml` as pure Material 3 token + FontLoader facade (~280 lines) | `CAppPreferences` + `CSidebarPreferences` (in `cpp/src/ui/`, aliased by `Theme.qml` for 100% API compat) | Medium |

---

# Part 1 — C++ Files Audit & Extraction Plans

---

## 1. `cpp/src/fs/file_pane_model.hpp` (486 L) & `.cpp` (2,086 L)

### 1.1 Distinct Responsibilities Mixed
1. Archive tree projection (`SArchiveListEntry`, `withImpliedArchiveDirs`, `archiveChildren`).
2. Pane location model & breadcrumbs (`ELocationKind`, `SPaneLocation`, parent navigation, display name, read-only/remote classification).
3. Navigation history & session state serialization (`mBackHistory`, `mForwardHistory`, `mSearchPreviousLocation`, `getState`/`restoreState`).
4. Glob pattern matching (`matchCharClass`, `globMatchIter`, `fnmatchGlob`).
5. Grouped visual-row grid model (`CGroupedRowsModel` — an entire second `QAbstractListModel` + spatial layout hit-testing).
6. Selection & rubber-band state (`mSelectedPaths`, `mBandBasePaths`, `mSelectionRevision`, 15 selection methods).
7. Location data loading across 7 location kinds + search (`startScan`, duplicate `entryFromPath`, `applyCustomIcon`).
8. Portal file-picker filter rules & MIME matching (`mDirsOnlyPicker`, `mPickerFilter`, `mPickerMimeMatcher`, `set_picker_rules`).
9. Entry JSON/QVariant serialization & group-run projection (`hexEncodePath`, `entryToJson`, `entryToVariant`, `groups_json`).
10. Extra-column metadata extraction (`mExtraColumns`, `mEntryMeta`, `mMetaGeneration`, `startMetadataExtraction`).
11. View preferences & persistence (`mShowHidden`, `mSortSpec`, `mViewMode`, `apply_view_prefs`).
12. Core `QAbstractListModel` row storage, incremental diff application, folder watcher, and heap-trim wiring.

### 1.2 Proposed New Classes / Files (`cpp/src/fs/`)

| New Class / Files | Ownership | Members & Functions Moving |
|---|---|---|
| `archive_entries.{hpp,cpp}` (stateless structs/functions) | Value data | `SArchiveListEntry`, `withImpliedArchiveDirs`, `archiveChildren` (`hpp:55-64`, `cpp:278-346`). **Breaks circular include** `archive_service.hpp <-> file_pane_model.hpp`. |
| `CGroupedRowsModel` (`grouped_rows_model.{hpp,cpp}`) | Qt parent-child owned by `CFilePaneModel` (`new CGroupedRowsModel(this)`) | Entire `CGroupedRowsModel` class (`hpp:67-132`, `cpp:348-588`). |
| `ELocationKind`, `SPaneLocation`, `CPaneHistory` (`pane_location.{hpp,cpp}`) | Non-QObject value members (`SPaneLocation mLocation; CPaneHistory mHistory;`) | `ELocationKind`, `SPaneLocation::{parse,toString}` + `parentLocation()`, `displayName()`, `isReadOnly()`, `isRemote()`, `breadcrumbsJson()`, `kindName()`; `CPaneHistory` owns `mBackHistory`, `mForwardHistory`, `mSearchPreviousLocation`, `toJson`/`fromJson`. |
| `CPaneSelection` (`pane_selection.{hpp,cpp}`) | Non-QObject value member (`CPaneSelection mSelection;`) | `mSelectedPaths`, `mBandBasePaths`, `mSelectionRevision` + all selection/band mutation & query methods (`isSelected`, `selectedPaths`, `clear`, `selectSingle`, `toggle`, `selectPaths`, `selectAll`, `invert`, `selectPattern`, `selectRange`, `selectGridRect`, `trim`, `beginBand`, `updateBandRows`, `endBand`, `computeShallowSize`). `CFilePaneModel` keeps thin `Q_INVOKABLE` forwarders. |
| `CPickerFilter` (`picker_filter.{hpp,cpp}`) | `std::unique_ptr<CPickerFilter> mPickerFilter;` (allows dropping `mime_matcher.hpp` & `portal_service.hpp` from `file_pane_model.hpp`!) | `mDirsOnlyPicker`, `mPickerFilter`, `mPickerMimeMatcher`, `setRules(...)` JSON parser (`cpp:1618-1660`), `matches(const SFileEntry&)` (`cpp:2033-2041`). |
| `CEntrySerializer` (`entry_serializer.{hpp,cpp}`) | Stateless static helpers | `hexEncodePath`, `thumbIdFor`, `parentPathView`, `entryToJson`, `entryToVariant`, `groupsJson`. |
| `CPaneDataLoader` (`pane_data_loader.{hpp,cpp}`) | Stateless worker service | `applyCustomIcon`, `loadLocation(...) -> TResult<std::vector<EntryPtr>>`, `runSearch(...)` (`cpp:1878-1993`). Replaces duplicate `entryFromPath` with `CDirectoryScanner::entryFor`. |
| *(Glob matching moves to `fs/file_filter.{hpp,cpp}`)* | Stateless | `matchCharClass`, `globMatchIter`, `fnmatchGlob` unified with `CDirectoryScanner::globMatch`. |

### 1.3 Code Smells Found
- **God-object (`file_pane_model.hpp:135-484`)**: 47 members, 29 `Q_PROPERTY`s, 67 `Q_INVOKABLE`s, 27 signals.
- **Circular include**: `archive_service.hpp:4` ↔ `file_pane_model.cpp:11`.
- **Dead members**: `mDirSizeLane` & `mSelSizeLane` (`hpp:481-482`; `cpp:617-618, 1170-1171, 1410, 1543, 1855`) are only `.cancel()`-ed and **never `.request()`-ed**; removing them drops `#include "size_totals.hpp"` from `file_pane_model.hpp`.
- **Duplicated logic with divergence**:
  - `entryFromPath()` (`cpp:139-171`) duplicates `CDirectoryScanner::entryFor()` (`directory_scanner.cpp:559-589`) with divergent symlink mtime and whitespace-trimmed `nameLower`.
  - `entryToJson` (`173-201`), `entryToVariant` (`203-231`), and `data()` (`636-668`) duplicate all 20 field projections.
  - `withImpliedArchiveDirs(*listed)` (`1966`) runs a second time even though `CArchiveService::list()` already calls it.
  - `globMatchIter` (`91-133`) duplicates `directory_scanner.cpp:globMatch` (`219-243`).
  - `groups_json` (`1478-1505`) duplicates `CGroupedRowsModel::rebuild` (`420-433`).
- **UI-thread blocking**: `setSelectedSizePaths` (`1542-1570`) runs synchronous `::lstat()` in a loop on the UI thread; `loadStarredSet()` (`1676`) and `releaseUnusedHeap()` (`607, 1475`) run on UI thread.
- **Spurious signal emissions**: unconditional `error_textChanged()` (`1902, 2011`), `directory_size_*Changed()` (`1858-1859`), `selection_size_*Changed()` (`1547-1548, 1568-1569`).
- **Hidden temporal coupling**: `mNavigating` guard (`hpp:478`, `cpp:1747-1749`) suppresses re-entrant QML rebuilds — must preserve behavior.
- **Unnecessary copy (`1969-1970`)**: copies archive `SFileEntry` instead of moving into `make_shared`.

### 1.4 Public / QML API Impact
**None.** All `Q_PROPERTY`s, signals, `Q_INVOKABLE`s, and `ERole`/`roleNames()` remain identical on `CFilePaneModel` (`LoafEngine`) and `CGroupedRowsModel`.

### 1.5 Risk & Extraction Order
- **Risk:** Low–Medium (well covered by `CFilePaneModelTest`, `CArchiveServiceTest`, `CDirectoryScannerTest`).
- **Order:** (1) `archive_entries` → (2) `grouped_rows_model` → (3) `pane_location` + `CPaneHistory` → (4) `entry_serializer` → (5) `pane_selection` → (6) `picker_filter` → (7) `pane_data_loader` → (8) remove dead `mDirSizeLane`/`mSelSizeLane`.

### 1.6 CMake, PCH, and Test Updates
- Add extracted `.hpp`/`.cpp` to `loaf_core_lib` in `CMakeLists.txt` (`AUTOMOC` handles `grouped_rows_model.hpp`).
- No PCH additions needed.
- Existing `test_file_pane_model.cpp` and `test_archive_service.cpp` stay green; add unit tests for `CPaneSelection`, `CPaneLocation`/`CPaneHistory`, and `CPickerFilter`.

---

## 2. `cpp/src/core/loaf_core.hpp` (350 L) & `.cpp` (2,084 L)

### 2.1 Distinct Responsibilities Mixed
1. System appearance, wallpaper `colors.json` watchers, D-Bus portal `SettingChanged`, hardware/host probes, icon/language settings.
2. Places, bookmarks, `placesConfig` ordering/hiding, and frequent directories.
3. Drive enumeration (`CDeviceWatcher`, `mDrives`) and async mount/unmount/eject/unlock/lock/rename.
4. Active operation registry & progress tracking (`SActiveOp`, `CProgressMonitor`, `mBusy`, `mOperationsJson`).
5. File operations, trash, `CUndoStack` async undo/redo, archives, starred, permissions, item inspection.
6. Desktop app/MIME launch, terminal/admin/custom-command launch, templates/scripts, MTP temp preview.
7. Network profiles (`mNetworkProfiles`, migration from `smbProfiles`), SMB LAN discovery + ignore list, and `CShareService` P2P sharing + `cloudflared`.

### 2.2 Proposed New Classes / Files (`cpp/src/core/`)
`CLoafCore` stays the sole QML-exposed `LoafCore` facade (~300–350 lines), owning QObject child controllers via **Qt parent-child ownership** (`new C...(this)`). Each async controller owns its own `CGuiDispatcher` invalidated in its own destructor (preventing child-teardown races during `~CLoafCore()`).

| New Class / Files | Base & Ownership | Members & Functions Moving |
|---|---|---|
| `COperationTracker` (`operation_tracker.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `SActiveOp`, `CProgressMonitor`, `mOpsMutex`, `mNextOpId`, `mActiveOps`, `mOperationsJson`, `mBusy`, `begin`/`update`/`end`/`cancel`/`cancelAll`. |
| `CShareController` (`share_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `SActiveShare`, `mActiveShares`, `mNextShareId`, `mCloudflaredReady`, `startShare`, `cancelShare`, `listSharesJson`, `shareLinksJson`, `isCloudflaredInstalled`, `installCloudflared`. |
| `CDriveController` (`drive_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `CDeviceWatcher`, `mDrives`, `mDrivesJson`, `mDispatcher`, `driveToJson`, `loadDrives`, 6 drive actions unified via `runDriveAction(...)`. |
| `CAppearanceController` (`appearance_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `mColorsDirWatcher`, `mColorsTargetWatcher`, `mIsDark`, `mWallpaperColorsJson`, `mHostname`, `mDeviceType`, `mPcName`, `mIconTheme`, `mLowEndHardware`, `mDispatcher`, `onPortalSettingChanged`, `syncColorsWatchers`, `reloadWallpaperColors`, `setPcCustomName`, startup probe. |
| `CAppLaunchService` (`app_launch_service.{hpp,cpp}`) | `QObject` child (for `mDispatcher` in `previewMtp`) or stateless helpers + tiny async wrapper | `openItem`, `openUri`, `openWith*`, `appsForMime`, `defaultApp*`, `usedMimeTypes`, `runExecutable`, `isRunnable`, `runCustomCommand`, `openTerminal`, `availableTerminalOptionsJson`, `openNewWindow`, `openAsAdmin`, `templatesJson`, `scriptsJson`, `runScript`, `previewMtp`. |
| `CNetworkController` (`network_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `mNetworkProfiles`, `mNetworkProfilesJson`, `mSmbProfilesJson`, `mSmbDiscoveredJson`, `mSmbDiscoveryScanning`, `mSmbDiscoveryEnabled`, `mDispatcher`, profile load/save/connect/disconnect, SMB discovery + unified `loadIgnoredSmbServers`/`saveIgnoredSmbServers`. |
| `CPlacesController` (`places_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` | `mPlacesJson`, `mFrequentDirsJson`, `mDispatcher`, `placesConfig` helpers, `buildStandardAndBookmarkPlaces`, `loadPlaces`, `allPlacesJson`, bookmark CRUD, `editPlace`, `movePlace`, `setPlaceHidden`, `resetPlaces`, `refreshFrequentDirs`. |
| `CFileOperationsController` (`file_operations_controller.{hpp,cpp}`) | `QObject`, child of `CLoafCore` (non-owning `COperationTracker*`) | `mUndoStack`, `mUndoBusy`, `mTrashEmpty`, `mDispatcher`, `transfer`, `checkConflicts`, trash/delete/restore/empty, create/symlink/rename/batchRename, undo/redo, compress/extract, starred, permissions, itemInfo/quickLook/dirSize/itemDetails. |

### 2.3 Code Smells Found
- **GUI-thread blocking on startup & config save**: `loaf_core.cpp:205, 2024-2077` — `loadNetworkProfiles()` and `saveNetworkProfiles()` call `profileToJson()`, which runs live `CNetworkService::findMountPoint()` + `CDriveManager::statvfsMount()` on the GUI thread AND persists ephemeral runtime fields (`connected`, `mount_point`, `used_bytes`, `percent`) into `config.json`.
- **GUI-thread `exists()` & PATH scans**: `all_places_json`/`move_place` (`588-595, 626-647`), `is_cloudflared_installed` (`1921-1923`), `open_as_admin` (`1588`).
- **Copy-paste duplication**: `ignoredSmbServers` JSON load/save ×3 (`1744, 1793, 1815`); 6 identical drive action wrappers (`724-836`); `undo()`/`redo()` (`1173-1231`); `is_runnable` (`1532`) duplicates `util::isExecutable`; 5 direct `QProcess::startDetached` calls instead of `spawnDetached()`.
- **Subtle bugs/flaws**:
  - `load_places()` (`507, 545`) reads `bookmarks()` twice.
  - `refreshTrashEmpty()` (`2009`) calls `CTrashService::list().empty()` (parses every `.trashinfo` file).
  - `batch_rename()` (`1166`) omits `CCustomIconStore::moved(...)`.
  - `canUndo()`/`canRedo()` (`107-112`) ignore `mUndoBusy` even though `mUndoBusy` emits their change signals.
  - `start_dir_size` (`1362-1365`) reaches into `CGuiDispatcher::SState`'s internal `mutex`/`target` instead of calling a helper `CGuiDispatcher::isAlive(token)`.
  - `mIsDark` initialized to `true` in `.hpp:318` vs `false` in `.cpp:187`.
  - Unused headers: `loaf_core.hpp:10, 18`, `loaf_core.cpp:29, 31`.

### 2.4 Public / QML API Impact
**None.** All 23 `Q_PROPERTY`s, 30 signals, and ~95 `Q_INVOKABLE`s remain verbatim on `CLoafCore`; `qml_types.hpp` is untouched.

### 2.5 Risk & Extraction Order
- **Risk:** Medium.
- **Order (bottom-up):** (1) `COperationTracker` → (2) `CShareController` → (3) `CDriveController` → (4) `CAppearanceController` → (5) `CAppLaunchService` → (6) `CNetworkController` → (7) `CPlacesController` → (8) `CFileOperationsController`.

### 2.6 CMake, PCH, and Test Updates
- Add the 8 `.hpp`/`.cpp` pairs to `loaf_core_lib` in `CMakeLists.txt`. No PCH changes.
- Existing `CLoafCoreTest`, `CCoreSkeletonTest` pass unmodified; add targeted tests for `COperationTracker`, `CPlacesController`, and `CNetworkController`.

---

## 3. `cpp/src/desktop/desktop_integration.hpp` (142 L) & `.cpp` (1,460 L)

### 3.1 Distinct Responsibilities Mixed
1. `.desktop` file discovery, parsing, locale resolution, global app cache, and `mimeapps.list` default-app management.
2. Shell tokenization, Freedesktop `Exec` field-code expansion, and shell wrapper generation.
3. Terminal emulator discovery (`kdeglobals`, `gsettings`, `helpers.rc`, built-in table), options JSON, and spawning.
4. XDG `user-dirs.dirs` parsing, default places (`Projects`/`Games`), and Templates / Nautilus scripts discovery & execution.
5. GTK-3.0 bookmarks, `recently-used.xbel` XML persistence, and `starred.json` persistence.

### 3.2 Proposed New Classes / Files (`cpp/src/desktop/`)
Retain `CDesktopIntegration` as a thin forwarding facade so all existing callers and `test_desktop_integration.cpp` stay 100% source-compatible:
1. **`CXdgCollectionsStore`** (`xdg_collections_store.{hpp,cpp}`) — `SBookmark`, bookmarks CRUD, `uriFor`, `recentFiles`/`addRecent` (encapsulated mutex), `starred`/`setStarred`.
2. **`CXdgUserDirs`** (`xdg_user_dirs.{hpp,cpp}`) — `SPlace`, `SMenuFile`, `parseUserDirs`/`userDirs`/`userDir`, `defaultPlaces`, `templates`, `scripts`, `runScript`.
3. **`CDesktopAppRegistry`** (`desktop_app_registry.{hpp,cpp}`) — `SDesktopApp`, encapsulated `std::shared_ptr<const std::vector<SDesktopApp>>` cache, `parseDesktopFile`, `allApps`, `findApp`, `mimeCovers`, `defaultFor*`, `appsForMime`, `setDefault*`, `clearDefault*`.
4. **`CDesktopLauncher`** (`desktop_launcher.{hpp,cpp}`) — `tokenizeCore`/`tokenize`/`tokenizeStrict`, `expandExec`, `usesShellSyntax`, `commandScript`.
5. **`CTerminalResolver`** (`terminal_resolver.{hpp,cpp}`) — `EWorkdirStrategyKind`, `SWorkdirStrategy`, `SResolvedTerminal`, `constexpr` terminal table, `availableTerminalOptionsJson`, `resolveTerminal*`, `terminalCommand`, `openTerminalIn` (plus `launchApp` in `desktop_integration.cpp` or a top-level launcher helper to keep the dependency graph strictly acyclic: `desktop_launcher` ← `terminal_resolver` ← `desktop_integration::launchApp`).

### 3.3 Code Smells Found
- 44 unrelated static methods in one god-class (`hpp:76-140`).
- Duplicated `".desktop"` stripping (`:125, 626, 667, 685, 697, 748`), duplicated `uriFor` (`:852` vs `:1226`), duplicated INI line-splitting (`:170, 310, 535, 770, 799, 1055`), duplicated `TERMINAL`/`XDG_CURRENT_DESKTOP` probing (`:965` vs `:983`), duplicated `Projects`/`Games` dir loops (`:1156-1186`).
- `allApps()` holds `gAppsMutex` across the entire disk scan (`:607-617`) and deep-copies the full vector on every call (`:609`).
- `setDefaultApp`/`clearDefaultApp` (`:736, 762`) spuriously invalidate the `.desktop` cache even though only `mimeapps.list` changed.
- Unbounded synchronous `runCapture("gsettings", ...)` (`:346`, `timeoutMs = -1`); O(12 × N) `tokenize()` in `availableTerminalOptionsJson` (`:906-916`); allocating `toLowerCopy` comparators (`:453, 615`).

### 3.4 Public / QML API Impact
**None** (pure C++ backend; facade preserves all signatures).

### 3.5 Risk & Extraction Order
- **Risk:** Low.
- **Acyclic Order:** (1) `xdg_collections_store` → (2) `xdg_user_dirs` → (3) `desktop_app_registry` → (4) `desktop_launcher` → (5) `terminal_resolver` → (6) slim `desktop_integration` facade.

### 3.6 CMake, PCH, and Test Updates
- Add 5 `.hpp`/`.cpp` pairs to `loaf_core_lib` in `CMakeLists.txt`. No PCH changes. `CDesktopIntegrationTest` passes unchanged.

---

## 4. `cpp/src/desktop/thumbnail_provider.hpp` (62 L) & `.cpp` (1,083 L)

### 4.1 Distinct Responsibilities Mixed
1. `QQuickAsyncImageProvider` adapter, `thumb://` ID parsing, directory cancellation tracking, pool dispatch, and heap-trim cooldown.
2. In-memory decoded `QImage` LRU cache with byte accounting.
3. Low-level `libpng` streaming box-filter decoder, `zTXt`-skipping disk-cache PNG reader, and metadata chunk stripping.
4. Freedesktop disk cache (flavor sizing, GLib URI + MD5 pathing, `QSaveFile` writing, `QWaitCondition` in-flight deduplication, background LRU eviction).
5. Freedesktop `.thumbnailer` discovery, `%i/%u/%o/%s` expansion, and `QProcess` timeout/cancellation execution.
6. Pipeline orchestration & image post-processing (cover crop, rounded corners).

### 4.2 Proposed New Classes / Files (`cpp/src/desktop/`)
1. **`CThumbnailMemoryCache`** (`thumbnail_memory_cache.{hpp,cpp}`) — `SThumbnailCacheKey`, `mMutex`, `mLru`, `mIndex`, `mTotalBytes`, `lookup`/`insert`/`clear`/`bytes`.
2. **`CThumbnailPngCodec`** (`thumbnail_png_codec.{hpp,cpp}`) — `CScopedFile`, `CPngReadGuard`, deduplicated `configureRgbaTransforms`, `readPngScaled`, `loadCachedThumbnail`, `stripTextChunks` (keeping caller-frame state discipline around `setjmp`!).
3. **`CExternalThumbnailerRunner`** (`external_thumbnailer_runner.{hpp,cpp}`) — `SThumbnailer`, `loadThumbnailers`, `thumbnailerFor`, `expandExec`, `render(...)` (`QProcess` block from `generate`).
4. **`CThumbnailDiskCache`** (`thumbnail_disk_cache.{hpp,cpp}`) — `SThumbnailFlavor`, `cacheRoot`, `flavorFor`, `glibFileUri`, `makePrivateDir`, RAII `CInflightGuard`, `store`, `evictCache`.
5. **Slim `CThumbnailProvider`** (`thumbnail_provider.{hpp,cpp}`) — `CThumbnailProvider`, `CThumbnailResponse`, private non-`QObject` `CThumbnailRunnable` (moved out of header!), `parseThumbId`, properly encapsulated `CThumbnailWork`.

### 4.3 Code Smells Found
- **Dedicated 3rd `QThreadPool mPool`** (`hpp:58`, `cpp:952-955`) + separate `bulkThreadPool()` eviction (`:865`), not wired into `shutdownThreadPools()`.
- **Cross-thread `QObject` delete hazard**: `CThumbnailRunnable` (`hpp:23-41`) inherits `QObject` (GUI thread) + `QRunnable` (`autoDelete = true`, deleted on worker thread).
- **Broken encapsulation**: `CThumbnailWork` (`:627-923`) has no `private:` section.
- **Exception-unsafe manual `gInflight.insert`/`remove`** (`:708-718`) without RAII guard.
- **Cancelled-waiter disk I/O bug** (`:698-707`): runs `loadCachedThumbnail` even if `stopped()` became true while waiting.
- **Duplicated 13-line libpng RGBA setup** (`:354-366` vs `:507-519`); duplicated `QImageReader::setAllocationLimit(64)` (`:742` vs `:876`); magic `16384` (`:879`) instead of `kMaxImageDimension`.
- **11 file-scope globals** (`:168-189, 237-240`); recursive `makePrivateDir` (`:579-584`) lacks root base-case check.

### 4.4 Public / QML API Impact
**None** (`image://thumb/...` URL scheme and `CThumbnailProvider` public API unchanged; `CThumbnailRunnable` has zero external callers).

### 4.5 Risk & Extraction Order
- **Risk:** Medium (concurrency + `setjmp`/libpng + `XDG_CACHE_HOME` test hooks).
- **Order:** (1) `thumbnail_memory_cache` → (2) `thumbnail_png_codec` → (3) `external_thumbnailer_runner` → (4) `thumbnail_disk_cache` → (5) slim `thumbnail_provider` (remove `QObject` from `CThumbnailRunnable`, remove private `mPool` in favor of `bulkThreadPool()`).

### 4.6 CMake, PCH, and Test Updates
- Add 4 `.hpp`/`.cpp` pairs to `loaf_core_lib` in `CMakeLists.txt`. No PCH changes.
- Existing `CThumbnailRenderersTest`, `CUndoAndServicesTest`, `CIconResolverTest` stay green; add tests for `CThumbnailMemoryCache`, `CThumbnailPngCodec`, and `CInflightGuard`.

---

## 5. `cpp/src/fs/directory_scanner.hpp` (157 L) & `.cpp` (950 L)

### 5.1 Distinct Responsibilities Mixed
1. File entry & sort-spec value types (`SFileEntry`, `EntryPtr`, `SClassifyResult`, `SSortSpec`).
2. Extension & MIME-category classification (`extension`, `isImageExt`, `isVideoExt`, `isAudioExt`, `classify`).
3. POSIX directory scanning & duplicate-name disambiguation (`CScopedDir`, `entryFor`, `scan`, `entriesForPaths`, `disambiguate*`).
4. Natural comparison, civil-date/size/name/type grouping, and sorting (`SDateGroupContext`, `naturalCmp`, `date*`, `*GroupLabel`, `compare*`, `sort*`).
5. Smart visibility filtering (`toLowerUtf8`, `lowerFilter`, `globMatch`, `parseSizeFilter`, `visible`).
6. Generic keyed list diff & patch (`SChangeRemove`/`Insert`/`Update`, `TListChange`, `diff*`, `apply*`).

### 5.2 Proposed New Classes / Files (`cpp/src/fs/`)
1. **`file_entry.hpp`** (header-only) — `SFileEntry`, `EntryPtr`, `SClassifyResult`, `SSortSpec`.
2. **`list_diff.hpp`** (header-only template) — `SChangeRemove`, `SChangeInsert`, `SChangeUpdate`, `TListChange`, `diff`/`apply`/`diffShared`/`applyShared`.
3. **`CFileClassifier`** (`file_classifier.{hpp,cpp}`) — `extension`, `isImageExt`, `isVideoExt`, `isAudioExt`, `classify`.
4. **`CFileFilter`** (`file_filter.{hpp,cpp}`) — `toLowerUtf8`, `lowerFilter`, `parseSizeFilter`, `SCompiledFilter`, `visible`, AND unified `fnmatchGlob` (merged from `file_pane_model.cpp`).
5. **`CFileSorter`** (`file_sorter.{hpp,cpp}`) — `SDateGroupContext`, `SDateBucketKey`, `SDateGroupInfo`, `naturalCmp`, grouping, and sorting.
6. **Slim `CDirectoryScanner`** (`directory_scanner.{hpp,cpp}`) — `scan`, `entryFor`, `entriesForPaths`, `disambiguate*`, plus thin forwarding wrappers for moved statics so callers/tests stay unbroken.

### 5.3 Code Smells Found
- Static-method god-class (26 methods across 6 domains, 0 state).
- `dateBucketKey` (`722-747`) & `dateGroupLabel` (`749-773`) duplicate civil-day math (`dateGroupInfo` runs `localtime_r` twice!).
- `sizeBucketRank` (`104-116`) & `sizeGroupLabel` (`809-821`) duplicate size thresholds.
- `entryFor` (`559-589`) & `scan` (`619-655`) duplicate symlink-stat + `SFileEntry` assembly.
- Hot-path work inside comparators/predicates: `localtime_r` + `extension()` alloc + `nameGroupLabel()` QString round-trip inside `std::ranges::sort` (`151-217`), and `parseSizeFilter` inside `visible()` (`892`).
- Unused `#include <set>` in `directory_scanner.hpp:12`.

### 5.4 Public / QML API Impact
**None** (not QML-exposed; forwarding wrappers preserve C++ caller/test compatibility).

### 5.5 Risk & Extraction Order
- **Risk:** Low (`CDirectoryScannerTest` has exhaustive matrix & randomized diff tests).
- **Order:** (1) `file_entry.hpp` → (2) `list_diff.hpp` → (3) `file_classifier` → (4) `file_filter` → (5) `file_sorter` → (6) slim `directory_scanner`.

### 5.6 CMake, PCH, and Test Updates
- Add new headers/sources to `loaf_core_lib` in `CMakeLists.txt`. No PCH changes. `CDirectoryScannerTest` passes unchanged; add focused `CFileFilter`/`CFileClassifier` tests.

---

## 6. `cpp/src/desktop/portal_service.hpp` (172 L) & `.cpp` (930 L)

### 6.1 Distinct Responsibilities Mixed
1. `file://` URI codec & file-filter domain model (`EFilterKind`, `SFilterPattern`, `SFilter`, glob normalization/matching, extension extraction).
2. Portal request JSON schema validation & normalization (`isValidDbusRequestHandle`, `normalizeRequest*`).
3. QtDBus wire structs, `QDBusArgument` marshaling, and D-Bus ↔ JSON codec (`buildRequestJson`, `resultsFromJson`).
4. D-Bus service registration, pending request lifecycle, and D-Bus adaptors (`CPortalService`, `CPortalFileChooserAdaptor`, `CPortalRequestAdaptor`).

### 6.2 Proposed New Classes / Files (`cpp/src/desktop/`)
1. **`portal_filter.{hpp,cpp}`** (`namespace loaf::portal`, zero QtDBus dependency!) — `EFilterKind`, `SFilterPattern`, `SFilter`, `normalizeGlob`, `globExtension`, anonymous `globMatch`, `pathToFileUri`, `fileUriToPath`. **Lets `file_pane_model.hpp` (and transitively all QML modules) drop QtDBus headers!**
2. **`portal_request_normalizer.{hpp,cpp}`** (`namespace loaf::portal`, zero QtDBus dependency) — `isValidDbusRequestHandle`, `normalizeRequest(const QJsonObject&)` (eliminates double-parse!), `normalizeRequest(std::string_view)`, `normalizeRequestJson`.
3. **`CPortalDbusCodec`** (`portal_dbus_codec.{hpp,cpp}`) — `SPortalPattern`/`Filter`/`ChoicePair`/`Choice`, `QDBusArgument` operators, `registerMetaTypes()`, `buildRequestObject()` (returns `QJsonObject` directly!), `resultsFromJson()`.
4. **Slim `CPortalService`** (`portal_service.{hpp,cpp}`, ~150 L `.cpp`) — D-Bus service & adaptors; re-includes `portal_filter.hpp` & `portal_request_normalizer.hpp`.

### 6.3 Code Smells Found
- **Triple JSON serialize/parse round-trip** in `CPortalService::start` (`837-845`).
- **QtDBus header pollution** into `file_pane_model.hpp:5` → `qml_types.hpp` → all 8 QML libraries.
- **Dead member**: `mNativeBridge` (`hpp:124`) is never read; `SPendingRequest::requestObject` (`hpp:116`) is a raw `QObject*` instead of `QPointer<QObject>`.
- **Ignored `registerObject` return value** (`800`); external-linkage `portal::globMatch` (`236`) without header declaration.
- **Per-file `toLowerCopy` + `std::function`** in `SFilter::matches` (`306-316`) called in `CFilePaneModel` hot loop.

### 6.4 Public / QML API Impact
**None** (D-Bus interface and `CNativeBridge` signals/methods untouched).

### 6.5 Risk & Extraction Order
- **Risk:** Low.
- **Order:** (1) `portal_filter` (update `file_pane_model.hpp`) → (2) `portal_request_normalizer` → (3) `portal_dbus_codec` → (4) slim `portal_service`.

### 6.6 CMake, PCH, and Test Updates
- Add 3 `.hpp`/`.cpp` pairs to `loaf_core_lib` in `CMakeLists.txt`. No PCH changes. `CPortalServiceTest` passes unchanged.

---

## 7. `cpp/src/network/network_service.hpp` (108 L) & `.cpp` (809 L)

### 7.1 Distinct Responsibilities Mixed
1. Network profile URI construction, GVFS/CIFS mount detection, usage metrics, and GIO mount/unmount lifecycle (~460 L).
2. SMB LAN discovery & multi-protocol parsers (`avahi`, `nmblookup`, `gio`, `smbclient`, WS-Discovery XML) (~260 L).
3. Libsecret / `secret-tool` keyring lookup/store/clear (~75 L).

### 7.2 Proposed New Classes / Files (`cpp/src/network/`)
1. **`CSmbDiscovery`** (`smb_discovery.{hpp,cpp}`) — `SDiscoveredServer`, `parseAvahiLine`, `parseNmblookup`, `parseGioNetwork`, `parseSmbclientShares`, `xmlTagText`, `hostFromUrl`, `parseWsDiscoveryResponse`, `discoverSmbServers`.
2. **`CNetworkKeyring`** (`network_keyring.{hpp,cpp}`) — `kGvfsSchema`, `keyringAttributes`, `lookupPassword`, `storePassword`, `clearPassword`.
3. **Slim `CNetworkService`** (`network_service.{hpp,cpp}`, ~430 L) — profiles, URIs, mount detection, usage, `mountProfile`/`unmountProfile`.

### 7.3 Code Smells Found
- Pulls `../fs/trash_service.hpp` solely for `unescapeMount` (`:4, 402`) while maintaining a weaker buggy `unescapeMountField()` (`:81-95`) for CIFS.
- Duplicates `isRemoteFilesystem()` (`:97-102`, also in `search_service.cpp:48-52`) and `percentEncodeComponent()` (`:47-59`, 4 copies across codebase).
- `xmlTagText`/`hostFromUrl`/`parseWsDiscoveryResponse` (`:541-608`) have zero production callers (only unit tests).

### 7.4 Public / QML API Impact
**None** (pure C++ backend; only 1 production caller of discovery: `loaf_core.cpp:1743`).

### 7.5 Risk & Extraction Order
- **Risk:** Low.
- **Order:** (1) extract shared mount/URI utilities from `trash_service` → (2) `smb_discovery` → (3) `network_keyring`.

### 7.6 CMake, PCH, and Test Updates
- Add `smb_discovery.{hpp,cpp}` and `network_keyring.{hpp,cpp}` to `loaf_core_lib` in `CMakeLists.txt`. Update `loaf_core.cpp` and `test_network_service.cpp`.

---

## 8. `cpp/src/desktop/native_bridge.hpp` (145 L) & `.cpp` (797 L)

### 8.1 Distinct Responsibilities Mixed
1. QML singleton facade, startup bootstrap, translation loader, fonts, Phosphor glyphs, async checksums, MIME/stat helpers.
2. Application-wide `CInputEventFilter` (mouse/drag capture, Space tap/hold, Ctrl+Wheel zoom, smooth scroll animation — ~160 L).
3. Multi-protocol system clipboard manager (`x-loaf-files`, `gnome-copied-files`, `text/uri-list` + `x-kde-cutselection` — ~130 L).
4. Session D-Bus single-instance & `FileManager1` adaptors + `kmtpd5` bridge (`CLoafAppAdaptor`, `CFileManager1Adaptor`, `forwardToRunningInstance`).

### 8.2 Proposed New Classes / Files (`cpp/src/desktop/`)
`CNativeBridge` stays a ~300-line QML singleton facade owning QObject collaborators via Qt parent-child ownership:
1. **`CInputEventFilter`** (`input_event_filter.{hpp,cpp}`, `QObject` child) — smooth scroll + Space/Ctrl+Wheel/drag-button capture; emits signals connected to `CNativeBridge` (eliminates raw `CNativeBridge* mBridge` back-pointer!).
2. **`CClipboardService`** (`clipboard_service.{hpp,cpp}`, `QObject` child) — `mCache`, `mCached`, `mHasFiles`, `setFiles`, `files`, `hasFiles`, `setText`, `clearIfOurs`, `refreshCache`.
3. **`CAppDbusService`** (`app_dbus_service.{hpp,cpp}`, `QObject` child) — `CLoafAppAdaptor`, `CFileManager1Adaptor`, `mRegistered` idempotency guard, `registerServices`, `connectMtpSignals`, `forwardToRunningInstance`, `decodeOpenPaths`, `sanitizeOpenMode`.

### 8.3 Code Smells Found
- 3 `Q_OBJECT` classes buried inside `native_bridge.cpp` (`:69-116, 183-311`, forcing `#include "native_bridge.moc"`).
- File-scope mutable globals (`gPendingLanguage`, `gTranslator`, `gAlphaBuffer` `:58-60`).
- `configureStartup` (`:386-411`) is not idempotent (leaks duplicate D-Bus hosts & duplicate connections if recalled).
- Thread-unsafe `std::strerror(errno)` inside `bulkThreadPool()` lambda (`:679, 697`).
- Unused headers: `native_bridge.hpp:5-6, 16`, `native_bridge.cpp:31`.

### 8.4 Public / QML API Impact
**None.** `NativeBridge` singleton (`qml_types.hpp:72-82`), properties, signals, `Q_INVOKABLE`s, and static bootstrap methods are 100% preserved.

### 8.5 Risk & Extraction Order
- **Risk:** Low–Medium.
- **Order:** (1) `CInputEventFilter` → (2) `CClipboardService` → (3) `CAppDbusService`.

### 8.6 CMake, PCH, and Test Updates
- Add 3 `.hpp`/`.cpp` pairs to `loaf_core_lib` in `CMakeLists.txt`. `CNativeAndShapesTest` passes unchanged; add unit tests for `CClipboardService` and `CInputEventFilter`.

---

## 9. `cpp/src/desktop/file_info_provider.hpp` (71 L) & `.cpp` (793 L)

### 9.1 Distinct Responsibilities Mixed
1. Quick Look preview & UTF-8 text head reader (~225 L).
2. Properties dialog inspection & recursive POSIX permission mutation (~260 L).
3. Extra column catalog & chunked ExifTool metadata extraction (~270 L).

### 9.2 Proposed New Classes / Files (`cpp/src/desktop/`)
1. **`CMetadataExtractor`** (`metadata_extractor.{hpp,cpp}`) — `SColumnDef`, `kExtraColumns`, `metadataCatalogJson`, `isExtraColumn`, `formatPermissionBits`, `populateFromExifObject`, `extractBatch` (decomposed into stat + ExifTool helpers).
2. **`CQuickLookProvider`** (`quick_look_provider.{hpp,cpp}`) — `SQuickLook`, `SReadHeadResult`, `kPreviewBytes`, `previewLanguage`, `readHead`, `quickLook`.
3. **Slim `CFileInfoProvider`** (`file_info_provider.{hpp,cpp}`, ~280 L) — `itemInfo`, `setPermissions`, `modeString`, shared POSIX helpers (with optional forwarding stubs or direct updates to its 4 C++ callers).

### 9.3 Code Smells Found
- **Cross-thread race (`:292`) & double MIME scan (`:392, 454`)**: `quickLook()` runs on `interactiveThreadPool()` while calling `CNativeBridge::instance()->mimeType()`, touching unguarded `CNativeBridge::mMimeDb`.
- **Mount-prefix bug (`:134`)**: `target.starts_with(mp)` lacks `'/'` boundary check (`/mnt/ab` matches `/mnt/a`).
- Internal duplication across the 3 sections: permission bits (`:359` vs `:583`), `statx` birth time (`:444` vs `:695`), `QImageReader` dimensions (`:458` vs `:701`), dir entry counting (`:277` vs `:404`), `read_symlink` (`:414` vs `:723`).
- `previewLanguage` (`:188-225`): 17-branch `if`/`||` chain (CC ~70).
- `populateFromExifObject` (`:602-653`): eagerly parses all ~28 ExifTool fields even when unrequested.

### 9.4 Public / QML API Impact
**None** (pure C++ backend).

### 9.5 Risk & Extraction Order
- **Risk:** Low.
- **Order:** (1) decouple `CNativeBridge` MIME lookup & deduplicate internal helpers → (2) `CMetadataExtractor` → (3) `CQuickLookProvider`.

### 9.6 CMake, PCH, and Test Updates
- Add `metadata_extractor.{hpp,cpp}` and `quick_look_provider.{hpp,cpp}` to `loaf_core_lib`. Update `test_file_info_provider.cpp` / `test_undo_and_services.cpp`.

---

## 10. `cpp/src/desktop/icon_resolver.hpp` (63 L) & `.cpp` (790 L)

### 10.1 Distinct Responsibilities Mixed
`icon_resolver.hpp` already defines **two completely unrelated public classes** sharing zero state:
1. **`CIconResolver`** (~480 L): Freedesktop Icon Theme Spec parsing, system theme detection, hot-path LRU icon resolution.
2. **`CCustomIconStore`** (~280 L): Per-path custom icon persistence (`CSettingsStore`), owned image copy/deletion, async GIO metadata syncing.

### 10.2 Proposed New Classes / Files (`cpp/src/desktop/`)
1. **`CCustomIconStore`** (`custom_icon_store.{hpp,cpp}`) — moves `CCustomIconStore` public API verbatim + encapsulated mutex/cache + deduplicated single sequential `gio` task on `bulkThreadPool()`.
2. **`CIconResolver`** (`icon_resolver.{hpp,cpp}`, ~480 L) — encapsulates its 6 file-scope `g*` globals into internal `CIconLruCache` / `CThemeCache` classes.

### 10.3 Code Smells Found
- Two unrelated classes in one header/source pair (`hpp:32-61`).
- 8 file-scope mutable globals (`:90-99, 213-214`).
- `setSpec`/`clear` (`:691-693, 786-787`) spawn **2 concurrent `gio` subprocesses on `interactiveThreadPool()`** for the same file (pool starvation + GVFS race).
- Hot-path regressions: full `SIconTheme` value-copy on every `lookupChain` step (`:419-451`), 2 `std::string` allocs per LRU cache hit (`:480`), Pass-2 root-priority overwrite bug (`:120-128`), scanning `"hicolor"` twice per miss (`:491-498`), reading `index.theme` 3× per theme in `installedThemes()` (`:544-548`), dead variable `ec` (`:784`).

### 10.4 Public / QML API Impact
**None** (update `#include` in 4 C++ files: `loaf_core.cpp`, `file_pane_model.cpp`, `file_info_provider.cpp`, `test_icon_resolver.cpp`).

### 10.5 Risk & Extraction Order
- **Risk:** Low.
- **Order:** (1) extract `custom_icon_store.{hpp,cpp}` → (2) consolidate `gio` calls onto single `bulkThreadPool()` task → (3) encapsulate `CIconResolver` caches.

### 10.6 CMake, PCH, and Test Updates
- Add `custom_icon_store.{hpp,cpp}` to `loaf_core_lib`. Update `#include` in `test_icon_resolver.cpp`.

---

## 11. Mid-Sized Files (~480–630 L) — Keep Cohesive vs. Targeted Splits

| File | LOC | Decision & Rationale |
|---|---:|---|
| `fs/archive_service.{hpp,cpp}` | 630 | **Keep cohesive.** Single responsibility (safe CLI archive ops over `tar`/`7z`/`zip`). Only deduplicate internal `isTarKind`, `make7zStdinPassword`, `runAndCleanup`, and drop local `toLowerAscii`. |
| `network/mtp_service.{hpp,cpp}` | 602 | **Keep cohesive.** Single domain (MTP URI + `kmtpd` D-Bus). Deduplicate internal `connectKmtpDevice`/`connectKmtpStorage` and remove double `listDevices` D-Bus round-trip; keep `decodeEntries`/`decodeStatResponse` for `CMtpServiceTest`. |
| `fs/trash_service.{hpp,cpp}` | 565 | **Keep Trash cohesive; extract accidental shared utilities.** `CTrashService` is pulled into 5 unrelated modules solely for `unescapeMount`, `isVirtualFs`, `encodePath`/`decodePath`. Extract `cpp/src/core/mount_uri_util.{hpp,cpp}` (or add to `core/util.{hpp,cpp}`) with `unescapeMountField`, `isVirtualFs`, `isRemoteFs`, and `percentEncode*`, keeping 1-line forwarding wrappers on `CTrashService`. |
| `desktop/drive_manager.{hpp,cpp}` | 551 | **Keep cohesive.** Single responsibility (`lsblk`/MTP enumeration + `udisksctl`/D-Bus lifecycle). Internally split 88-line `walkBlock` into `buildDriveDisplayName` + `buildBlockDrive` and deduplicate MTP `SDrive` construction. |
| `core/settings_store.{hpp,cpp}` | 487 | **Optional targeted split (recommended if clean boundaries desired, low risk).** Over 53% of the file (~260 L) is the privileged `CAdminSnapshot` security boundary, and `visits.json` (`CVisitTracker`, ~75 L) has completely separate mutexes/cache/file. Extracting `core/admin_snapshot.{hpp,cpp}` and `core/visit_tracker.{hpp,cpp}` (with forwarding stubs in `CSettingsStore`) isolates the security-critical allowlist cleanly. Also fixes `filterLocalPlacesJson` `"pc"` vs `"pc://"` mismatch (`:409`). |
| `desktop/theme_engine.{hpp,cpp}` | 487 | **Keep cohesive.** Compact color-math & wallpaper-palette engine. Internally decompose 134-line `normalizeWallpaperColors` with a `SPaletteScheme` struct (eliminating the 17-parameter `makeMap` lambda) and reuse `util::toLowerCopy`. |

### Bonus Small C++ Splits Surfaced During Audit
1. **`ui/loaf_format.{hpp,cpp}` (332 L) → extract `ui/quick_look_formatter.{hpp,cpp}` (`CQuickLookFormatter`)**: 63% of `loaf_format.cpp` (210 L) is a syntax-highlighter & Markdown-to-HTML renderer sitting inside a hot-path number/byte/date formatting QML singleton. Zero QML API impact (`CLoafFormat::formatQuickLookHtml` delegates 1 line). Risk: **Very low**.
2. **`network/share_service.{hpp,cpp}` (427 L) + `graphics/qr_code_item.{hpp,cpp}` (222 L) → extract `graphics/qr_encoder.{hpp,cpp}` + `graphics/sg_geometry_util.hpp`**: Removes duplicated `libqrencode` wrapping (drops `#include <qrencode.h>` from both files) and duplicated `appendRoundedRect()` triangulation between `qr_code_item.cpp` and `selection_overlay_item.cpp`. Zero QML API impact. Risk: **Low**.

---

# Part 2 — QML Files Audit & Extraction Plans

All QML extractions respect the acyclic module DAG (`CMakeLists.txt:278`):
`Loaf.Core -> Loaf.Theme -> Loaf.Shaders -> Loaf.Components -> {Loaf.FilePane, Loaf.Dialogs, Loaf.Settings} -> Loaf.App -> Loaf`

And enforce: `pragma ComponentBehavior: Bound`, strict ordering (`id` → properties → signal handlers → children), `LazyOverlayLoader` for all deferred overlays/menus/dialogs, and moving domain logic to C++.

---

## 12. `qml/main.qml` (7,166 L — `Loaf`)

### 12.1 Distinct Responsibilities Mixed (15!)
1. Root `ApplicationWindow` shell, portal-only visibility, heap-release trigger.
2. Per-directory / ancestor-inherited / universal view-preferences store & 500-entry LRU (`viewPrefsManager`, L51–259).
3. Multi-tab & split-pane state machine, title derivation, session JSON sanitization/persistence (L266–342, L932–1353).
4. CLI/D-Bus open-request grouping & `PickerWindow` lifecycle registry (L678–706, L1355–1485).
5. File-action orchestration (open/archive/MTP, clipboard, conflict-checked transfer, drop negotiation, two-step empty-trash arming) (L708–931, L3734–3770).
6. Drive mount/unlock auto-open & `LoafCore` operation-completion post-processing (L344–401, L1841–1958).
7. 44 global `Shortcut`s, Space tap-vs-hold QuickLook state machine, Back/Forward mouse, grid key & type-to-filter dispatcher (L1486–1839).
8. Multi-instance QuickLook window z-order manager (L406–446).
9. Drag-and-drop coordinator (`dragManager`, `dragProxy`, `dragGhost`, 750ms spring-open timer) (L3614–3733).
10. Top toolbar chrome (868 L: admin badge, nav chip, window/tab chip, editable path/breadcrumbs, search bar, M3E view button, empty-trash chip) (L2049–2916).
11. Tab strip UI with pointer drag-to-reorder physics & split-tab drops (L3039–3389).
12. Workspace stage (animated split `FilePane`s + lazy `SettingsView`/`PCView`) (L3391–3576).
13. Context menu model builders & custom ordering/filtering (852 L + 5 inline menus) (L3772–4913, L5022–5689).
14. Massive inline modal dialogs (`CustomizeSidebarDialog` 745 L, `CustomizeContextMenuDialog` 349 L, `SymlinkDialog` 107 L) & 9 inline `LoafTextPrompt` Loaders (L4915–5021, L5258–5326, L5773–7166).
15. 23 hand-rolled `Loader`+`Connections`+`Timer` blocks duplicating `LazyOverlayLoader`.

### 12.2 Proposed Extractions
- **C++ Controllers** (`loaf_core_lib`, exposed in `Loaf.Core` via `qml_types.hpp`):
  - **`CViewPrefsController`** (`cpp/src/ui/view_prefs_controller.{hpp,cpp}`): moves `viewPrefsManager` (L61–259) — scope resolution, ancestor climbing, 500-dir LRU, JSON load/save, `bookshelf`→`grid` migration.
  - **`CSessionController`** (`cpp/src/ui/session_controller.{hpp,cpp}`): moves tab list mutations, `titleFromState`, `resolveTabDestination` (MTP/`file://`/`~`), `sanitizeSessionState`, `saveSession`/`restoreSession`, and CLI/D-Bus `groupOpenRequests`.
  - **`CContextMenuController`** (`cpp/src/ui/context_menu_controller.{hpp,cpp}`): moves the 28-entry `baseActions` catalog, `contextMenuOrder` persistence, unified `sortAndFilterMenu` (eliminating duplicate `shouldIncludeItem`/`shouldIncludeEmpty` and duplicate sort logic), `moveAction`, `resetOrder`.
  - **Extend `CNativeBridge`**: pure `fileUri`, `resolveDropAction` (centralizing external-Move safety rule), and `parseLocationInput` (`pc://`, `settings://<slug>`, `interface`→`appearance`).
- **QML Components**:
  - `Loaf.Dialogs` (all via `LazyOverlayLoader`): `SymlinkDialog.qml` (L4919–5006), `CustomizeSidebarDialog.qml` (L5932–6657), `CustomizeContextMenuDialog.qml` (L6821–7150), `MainTextPrompts.qml` (consolidates all 9 `LoafTextPrompt` Loaders into 1 parameterized overlay!).
  - `Loaf.App`: `ViewOptionsMenu.qml` (L5510–5674, lazy), `SearchSettingsMenu.qml` (L4796–4898, lazy), `ContextMenuHost.qml` (L3772–4790, L5022–5257, L5327–5505, all 5 menus lazy), `PathBar.qml` (shared in `Loaf.Components` with `PickerWindow`!), `SearchBar.qml` (L2525–2682), `TopToolbar.qml` (L2049–2916), `TabStrip.qml` (L3039–3389), `WorkspaceStage.qml` (L3391–3576), `DragCoordinator.qml` (L3614–3733), `GlobalShortcuts.qml` (L1486–1839), `OverlayHost.qml` (QuickLook manager + unified `LazyOverlayLoader`s + computed `anyModalOpen`).
- **Result:** `qml/main.qml` drops from **7,166 lines → ~350–450 lines** (clean composition root holding `ApplicationWindow`, `LoafCore`, `Theme`, `LoafTooltip`, and facade delegates).

### 12.3 Code Smells & Bugs Found
- **23× duplicated manual `Loader`+`Connections`+`Timer`** (missing `unloadTimer.stop()` on rapid reopen — race fixed by `LazyOverlayLoader`).
- **Exact duplicates**: `shouldIncludeItem` (L4423) == `shouldIncludeEmpty` (L4610); `sortMenuItems` (L3987) == `refreshActions` (L6999); "This PC" fallback repeated **9×**; Back-action logic duplicated (`L1580` vs `L2116`); `openWithMenu`/`setDefaultMenu` dedup loop (`L3816` vs `L3884`).
- **Bugs noted** (fix carefully in dedicated post-extraction commits if approved, NOT inside pure move commits):
  - Dead unreachable `if (place.kind === "network")` at `L2993–2997` (already returned at `L2967`).
  - Broken tooltip `viewIconBtn.accessibleName` / `viewTextView.accessibleName` (`L2755, L2843`) — `Rectangle` sets `Accessible.name`, not `accessibleName` (`undefined`).
  - `anyModalOpen` (`L509`) omits `pcRenamePromptLoader`, `driveRenamePromptLoader`, and `shareDialogLoader`.
  - `driveRowHover` `MouseArea` (`L6462`) nested inside `RowLayout` with `anchors.fill: parent`.
  - `toggleHidden` shortcut (`L1526`) bypasses `viewPrefs.setHidden()`, and `window.toggleShowHidden()` (`L48`) reads `pane0` instead of `window.engine`.
- **Ordering violations:** Root `ApplicationWindow` interleaves properties, `onVisibilityChanged`, `QtObject`, `Timer`s, `Connections`, `Shortcut`s, `LoafCore`, `Theme` across 7,000 lines.

### 12.4 Public / QML API Impact
**Zero breaking changes** to `window.*` properties/methods. One internal coupling update needed in `qml/settings/AppearanceTab.qml:726, 737, 756` (replace direct `customizeContextMenuDialogLoader`/`customizePlacesLoader` ID references with `window.openCustomizeContextMenu()` / `window.openCustomizeSidebar()`). Keep `id: core`, `id: theme`, `id: tooltip`, and aliases `dragManager`/`dragProxy` at root of `main.qml`.

### 12.5 Risk & Extraction Order
- **Risk:** Medium.
- **Order:** (1) Convert 23 manual Loaders to `LazyOverlayLoader` → (2) Extract `SymlinkDialog`, `CustomizeSidebarDialog`, `CustomizeContextMenuDialog` + update `AppearanceTab.qml` → (3) Consolidate 9 text prompts into `MainTextPrompts` → (4) Extract `CContextMenuController` → (5) Extract `ViewOptionsMenu`, `SearchSettingsMenu`, `ContextMenuHost` → (6) Extract `CViewPrefsController` → (7) Extract `CSessionController` + `CNativeBridge` drop/URI helpers → (8) Extract `PathBar`, `SearchBar`, `TopToolbar` → (9) Extract `TabStrip`, `WorkspaceStage` → (10) Extract `DragCoordinator`, `GlobalShortcuts`, `OverlayHost` + fix ordering.

### 12.6 CMake & Test Updates
- Add 3 C++ controllers to `loaf_core_lib` + register in `qml_types.hpp`; add 4 QML files to `loaf_qml_dialogs`, 11 QML files to `loaf_qml_app` (and `PathBar.qml` to `loaf_qml_components`). Add C++ unit tests for `CViewPrefsController`, `CSessionController`, `CContextMenuController`.

---

## 13. `qml/filepane/FilePane.qml` (2,698 L — `Loaf.FilePane`)

### 13.1 Distinct Responsibilities Mixed
1. Engine lifecycle, cursor/anchor selection, inline rename, drag/drop URL decoding.
2. List-view column catalog, widths, visibility, and settings persistence (166 L).
3. Connected-selection overlay geometry calculation (502 L total, 342 L pure JS geometry math).
4. Three view renderers (`GridView`, grouped `ListView` of `FileGridCard` rows, tabular `ListView` + sortable/resizable header).
5. Three duplicated rubber-band marquee + auto-scroll mouse handlers (~390 L).
6. Pane hero header, empty/error/loading states, header menu, and "Choose Details" column picker dialog.
7. Calendar midnight rollover timer.

### 13.2 Proposed Extractions
- **C++ Extractions** (`loaf_core_lib` / `Loaf.Core`):
  - Move connected-selection rect math (`L907–1248`, 342 L) into `CSelectionOverlayItem` / `CFilePaneModel`.
  - Extract `CListColumnsController` (`cpp/src/ui/list_columns_controller.{hpp,cpp}`) for column catalog, clamping, visibility, persistence (`L86–251`).
  - Move `urlsToPaths` (`L552–570`) → `CNativeBridge::urlsToPaths`; `formatCountWithSize` (`L40–52`) → `CLoafFormat::formatCountWithSize`; cursor/anchor helpers (`L335–468`) → `CFilePaneModel`.
- **QML Components** (`Loaf.FilePane`, `qml/filepane/`):
  `ColumnPickerDialog.qml` (via `LazyOverlayLoader`), `FilePaneHeader.qml`, `FilePaneEmptyState.qml`, `FileListHeader.qml`, `FileListRow.qml` (295 L delegate mirroring `FileGridCard.qml`), `RubberBandArea.qml` (deduplicates all 3 marquee blocks!), `FileGridView.qml`, `FileGroupedGridView.qml`, `FileListView.qml`, `FilePaneSelectionOverlay.qml`.

### 13.3 Code Smells & Performance Issues
- **Dead code:** `pane.showGameCarousel` (`L646`, nonexistent property), unused `discWidth` (`L615`), dead `cssColor()` (`L1008`).
- **Hot-path delegate performance smells:**
  - `L2259` & `FileGridCard.qml:43`: `pane.isSelected(path)` binds to `selection_revision`, forcing every visible delegate to re-evaluate JS on every click/marquee tick despite `SelectedRole` already existing in `CFilePaneModel`!
  - `L2261` & `FileGridCard.qml:24`: `JSON.parse(custom_icon)` inside every delegate.
  - `L2412–2434`: `Repeater` inside every `ListView` row linearly calls `findColumnDef` and binds to global `meta_revision`.
  - `L2300–2353`: Every list row eagerly instantiates `LoafIcon` + system `Image` + thumbnail `Rectangle`/`Image` + symlink badge regardless of whether used.
  - `L921 & L2118`: `JSON.parse(paneEngine.groups_json())` runs on every scroll/marquee frame!
- **Ordering violations** & up to 11 levels of nesting; heavy unqualified `window`/`core`/`dragManager` coupling (problematic when hosted in `PickerWindow`).

### 13.4 Public / QML API Impact
**None** for QML properties/signals/methods. **Test note:** `tests/check-date-groups.py:92-101` inspects `p.data` for `midnightTimer.lastDateKey`; keep `midnightTimer` as a direct child of `FilePane` (or update that test when moving rollover to C++).

### 13.5 Risk & Extraction Order
- **Risk:** High (core view component).
- **Order:** (1) `LazyOverlayLoader` + `ColumnPickerDialog` → (2) `FilePaneHeader` + `FilePaneEmptyState` → (3) `FileListHeader` + `FileListRow` → (4) `RubberBandArea` → (5) `FileGridView`, `FileGroupedGridView`, `FileListView` → (6) `FilePaneSelectionOverlay` + C++ selection geometry → (7) `CListColumnsController` + C++ cursor/URL helpers.

### 13.6 CMake & Test Updates
- Add 10 QML files to `loaf_qml_filepane` and `list_columns_controller.{hpp,cpp}` to `loaf_core_lib`. Add C++ tests for selection rects, columns, and `urlsToPaths`.

---

## 14. `qml/app/PCView.qml` (1,459 L — `Loaf.App`)

### 14.1 Distinct Responsibilities Mixed
1. Dashboard section customization (order, visibility, grid/carousel, persistence, reorder panel).
2. JSON parsing, merging, and byte-total aggregation across drives, remotes, bookmarks, discovered SMB servers, and quick places.
3. Context menu model builders for PC, Drives, and Remotes.
4. Hero header (shape emblem, hostname, storage summary, decorative shapes).
5. Rendering 6 dashboard sections + 3 lazy overlays.

### 14.2 Proposed Extractions
- **C++:** `CPcDashboardController` (`cpp/src/ui/pc_dashboard_controller.{hpp,cpp}`) — moves 5× `JSON.parse`, drive/remote merging, storage byte totals, and section customization normalization/persistence (`L18–352, L574–585`).
- **QML (`Loaf.App`):** `PcHeroHeader.qml`, `PcCustomizePanel.qml`, `PcPlacesSection.qml`, `PcFrequentSection.qml` (unifies grid/carousel chip), `PcNetworkSection.qml`; replace 3 bottom `Loader`s with `LazyOverlayLoader`; replace the 6 hidden branches inside `sectionDelegate` with a single `Loader` per section!

### 14.3 Code Smells & Performance Issues
- **6× hidden subtree multiplication (`L903–1342`)**: Every one of the 6 `sectionOrder` delegates instantiates ALL 6 section subtrees simultaneously and hides 5 via `visible`, creating 5 dead copies of every `Repeater`/`ListView`/`MaterialShape`/`DriveCard`/`RemoteCard`!
- **Dead code:** unused `moveSection()` (`L159–172`), dead `"games"` section key (`L146`), write-only `menuDrive` (`L355, L490`).
- **Unqualified `engine.set_path` / `window.*` coupling** and ordering violations.

### 14.4 Public / QML API Impact
**None** (zero external props; preserves visible `DriveCard` items expected by `tests/devices-navigation.inc.qml:127`).

### 14.5 Risk & Extraction Order
- **Risk:** Low–Medium.
- **Order:** (1) `LazyOverlayLoader` + dead code removal → (2) extract 5 section/header QML components + switch `sectionDelegate` to `Loader` → (3) extract `CPcDashboardController`.

### 14.6 CMake & Test Updates
- Add 5 QML files to `loaf_qml_app`; add `pc_dashboard_controller.{hpp,cpp}` to `loaf_core_lib` + unit tests in `test_ui_models.cpp`.

---

## 15. `qml/dialogs/PropertiesDialog.qml` (1,360 L — `Loaf.Dialogs`)

### 15.1 Distinct Responsibilities Mixed
1. Dialog shell, tab switching, multi-async backend coordination (`get_item_info`, `dir_size`, `details`, `open_with`, `checksums`, `permissions`, `rename`).
2. Shared dialog primitives (`SectionTitle`, `InfoRow`, `StatTile`, `PermChip`).
3. Hero summary card (icon/thumb/edit badge + `IconPickerDialog` loader + inline rename + quick-fact pills).
4. Six distinct tabs: Overview, Details, Permissions, Open With, Checksums, Storage.

### 15.2 Proposed Extractions
- **C++:** `CPropertiesController` (`cpp/src/ui/properties_controller.{hpp,cpp}`) for POSIX bitmask/octal/special-bit math (`0o777`/`0o7000`), metadata category grouping, checksum normalization/match, and raw size/device fields (stopping brittle `.split(" (")[0]` string surgery); plus `CLoafFormat::absoluteTime(qint64)`.
- **QML (`Loaf.Dialogs`):** `PropertiesInfoRow.qml`, `PropertiesStatTile.qml`, `PropertiesHeroCard.qml`, and the 6 tab files (`PropertiesOverviewTab.qml` .. `PropertiesStorageTab.qml`); replace `iconPickerLoader` (`L148–167`) with `LazyOverlayLoader`.

### 15.3 Code Smells & Bugs Found
- **Lifecycle bug (`L1053–1065`)**: `Connections { target: core; onPermissions_changed }` lives *inside* `permissionsTabComp`; switching tabs while chmod runs destroys the tab and drops the toast + `reloadInfo()`. Move to dialog root!
- **Fragile string parsing of pre-formatted strings (`L599, 687, 1257, 1306`)** and fragile `parent.parent.modelData` / `parent.parent.isMatch` (`L882, 1202`).
- Ordering violations (`Connections`/`Loader` before `readonly property` and inline `component`s).

### 15.4 Public / QML API Impact
**None** (`showFor(list)` and root properties unchanged).

### 15.5 Risk & Extraction Order
- **Risk:** Low.
- **Order:** (1) Move `onPermissions_changed` to root + `LazyOverlayLoader` for `IconPickerDialog` → (2) extract primitives & `PropertiesHeroCard` → (3) extract 6 tab files → (4) extract `CPropertiesController` + `CLoafFormat::absoluteTime`.

### 15.6 CMake & Test Updates
- Add 9 QML files to `loaf_qml_dialogs` and `properties_controller.{hpp,cpp}` to `loaf_core_lib` + tests.

---

## 16. `qml/app/Sidebar.qml` (1,152 L — `Loaf.App`)

### 16.1 Distinct Responsibilities Mixed
1. Presentation model assembly (`rebuildEntries` 172 L: JSON parsing, standard/network/custom-tab/drive partitioning, hidden/collapsed/picker filtering, section pruning, fingerprinting, scroll/focus restore workaround).
2. Animated selection highlight pill tracking (`selectionHighlight` + `updateHighlight`).
3. Drag-resize handle & width persistence.
4. Animated expand/collapse header toggle (`headerToggleItem`, 147 L).
5. Scrollable `placeList` with section dividers, bookmark drop zone, `RailButton` (254 L), and pinned Trash/Settings rows.

### 16.2 Proposed Extractions
- **C++:** `CSidebarModel` (`cpp/src/ui/sidebar_model.{hpp,cpp}`, `QAbstractListModel` in `Loaf.Core`) replacing `rebuildEntries()` with incremental row diffs (eliminates full `ListView` resets and `Qt.callLater` scroll/focus hacks).
- **QML (`Loaf.App`):** `SidebarResizeHandle.qml`, `SidebarHeaderToggle.qml`, `SidebarSectionDivider.qml`, `SidebarRailButton.qml` (with lazy `Loader { active: btn.emptyTrashAction }` for the Trash broom `MaterialShape` and `ThemedIcon` replacing duplicated Phosphor/`Image` switching). Switch `placeList` delegate to a `Loader` instead of instantiating BOTH `sectionHeader` and `RailButton` on every row!

### 16.3 Code Smells & Bugs Found
- **Severe delegate waste (`L654–797, L1001–1047`)**: Every row instantiates BOTH a `sectionHeader` (with `DropArea`) AND a `RailButton` (with a Trash broom `MaterialShape` + 10+ `Behavior`s!).
- **`PickerWindow` runtime coupling bug (`L341, L1051`)**: Calls `window.systemIcon(...)` and `window.contentItem` directly, but `PickerWindow.qml` uses `id: picker` (not `window`). Switching to `ThemedIcon` and `Window.window.contentItem` eliminates the latent `ReferenceError`.
- Linear highlight scan on every width animation frame (`L448`); ordering violations.

### 16.4 Public / QML API Impact
- **None** for `main.qml` and `PickerWindow.qml`.
- **Flagged test contract (`tests/check-sidebar-highlight.py`):** preserves `selectionHighlight.targetY`/`targetHeight`, `placeList.itemAtIndex(idx).button`, and `accessibleName`; note `L119/126` index `placeList.model[lastIdx].kind` assuming a JS array — switching `placeList.model` to `QAbstractListModel` requires updating those 2 test lines (flagging explicitly for approval before Phase 3).

### 16.5 Risk & Extraction Order
- **Risk:** Medium.
- **Order:** (1) Fix `window.systemIcon` → `ThemedIcon` & `Window.window.contentItem` → (2) extract 4 QML components + lazy broom `Loader` → (3) switch `placeList` delegate to `Loader` → (4) extract `CSidebarModel` (with user confirmation on `check-sidebar-highlight.py` update).

### 16.6 CMake & Test Updates
- Add 4 QML files to `loaf_qml_app`; add `sidebar_model.{hpp,cpp}` to `loaf_core_lib` + tests.

---

## 17. `qml/app/PickerWindow.qml` (1,035 L — `Loaf.App`)

### 17.1 Distinct Responsibilities Mixed
1. XDG Desktop Portal FileChooser state machine (initial folder/filter/choice resolution, GTK mnemonic unescaping, extension rewriting on filter change, 85-line `acceptRequest` validation + overwrite detection, D-Bus JSON serialization).
2. Window keyboard handling & header bar.
3. Navigation toolbar: path bar + breadcrumbs (233 L, duplicating `main.qml`) + search box (84 L).
4. Split browser body (`Sidebar` + `FilePane`), portal footer (choices, save name, file type, actions), and overwrite confirmation dialog.

### 17.2 Proposed Extractions
- **C++:** `CPickerController` (`cpp/src/ui/picker_controller.{hpp,cpp}`) — moves `acceptLabel` mnemonic stripping, `updateSaveExtension`, initial request resolution, `acceptRequest` validation/overwrite decision, and D-Bus response serialization (`L26–192, L253–373`).
- **QML:** Shared `qml/components/PathBar.qml` (`Loaf.Components`, shared with `main.qml`!), `qml/app/PickerSearchBox.qml`, `qml/app/PickerFooter.qml`, `qml/app/PickerOverwriteDialog.qml` (hosted via `LazyOverlayLoader`).

### 17.3 Code Smells Found
- 250+ lines of portal protocol & filesystem validation logic in QML JS (`L57–192, L253–373`).
- Duplicated `systemIcon`, `ThemedIcon` pair, `pathBar`, `searchBox`, and `overwriteDialogLoader`.
- In-place JS map mutation `picker.choiceValues[id] = ...` (`L886, L909`) breaks QML reactivity.
- Ordering violations (`LoafTooltip` before properties/signals).

### 17.4 Public / QML API Impact
**None** (`required property var request`, `dismiss()`, `signal finished(string handle)` preserved).

### 17.5 Risk & Extraction Order
- **Risk:** Low–Medium.
- **Order:** (1) `ThemedIcon` + `LazyOverlayLoader`/`PickerOverwriteDialog` → (2) `PathBar` (shared) + `PickerSearchBox` + `PickerFooter` → (3) `CPickerController` + unit tests.

### 17.6 CMake & Test Updates
- Add `PathBar.qml` to `loaf_qml_components`; 3 QML files to `loaf_qml_app`; `picker_controller.{hpp,cpp}` to `loaf_core_lib` + tests in `test_portal_service.cpp`.

---

## 18. `qml/theme/Theme.qml` (938 L — `Loaf.Theme`)

### 18.1 Distinct Responsibilities Mixed
1. Material 3 design tokens (color palettes, high-contrast overrides, semantic overlays, premultiplied Wayland `windowBackground`, `backdropSurface`, `outlineAlpha`, radii, density, font scale, M3E springs/durations).
2. Application-wide preferences store & persistence (**55+ non-theme settings** including Share password/throttle/tunnel, SMB discovery, Archive action, Context menu mode, Toolbar ops, Click-to-open/rename, Search contents — 234-line `loadSettings()` + 84 lines of `on*Changed: writeSetting(...)`).
3. Sidebar customization CRUD (`sidebarHiddenDrives`, `sidebarCollapsedSections`, `sidebarCustomTabs` — 125 lines of JS object cloning/filtering, `L723–847`).
4. 8 `FontLoader`s + `NativeBridge` font/scroll synchronization (`L236–365`).
5. Facade wrappers to `KeymapRegistry`, `LoafFormat`, and `Messages` (`resolveRustMessage`, `L91–230`).

### 18.2 Proposed Extractions
- **C++ (`cpp/src/ui/`):**
  - **`CAppPreferences`** (`app_preferences.{hpp,cpp}`, `QObject` singleton or child of `Theme`): owns all 55+ typed `Q_PROPERTY`s with clamping, legacy migrations (`shareProvider: "lan"->"local"`, `showNewTabWindowButtons`), `CSettingsStore` load/save, and `NativeBridge` side-effect notifications. Eliminates 234-line `loadSettings()` and 84-line `on*Changed` cascade!
  - **`CSidebarPreferences`** (`sidebar_preferences.{hpp,cpp}`, or sub-object of `CAppPreferences`): owns `sidebarHiddenDrives`, `sidebarCollapsedSections`, `sidebarCustomTabs` CRUD (`L723–847`) with proper C++ validation and JSON persistence.
- **QML (`qml/theme/Theme.qml`, drops from 938 L → ~280 L):**
  - Keeps Material 3 tokens, `FontLoader`s, and `property alias` forwarders to `CAppPreferences` / `CSidebarPreferences` so **every existing `theme.<prop>` binding across all 69 QML files continues working with zero QML API breaks!**
  - *(Note: `resolveRustMessage` retains its exact method name for QML compatibility.)*

### 18.3 Code Smells Found
- **Severe God-Object:** Non-theme domain settings (`sharePassword`, `shareThrottleKbps`, `smbAutoDiscovery`, `archiveOpenAction`, `sidebarCustomTabs`) live inside `Theme.qml`!
- **234-line imperative `loadSettings()`** + **84 lines of boilerplate `on*Changed`** duplicating C++ `CSettingsStore` clamping/defaults in JS.
- **125 lines of manual immutable JS array/object cloning (`Object.assign`, `.slice()`, `.map()`, `.filter()`)** for sidebar custom tabs (`L723–847`).
- **Eagerly constructs all 8 `palettes` maps** (`L375–384`) on startup even though only `activePalette` is needed unless `AppearanceTab` opens.
- **Ordering violations:** `property bool loaded: false` (`L850`) and `Component.onCompleted` (`L852`) appear at the bottom after 350 lines of functions.

### 18.4 Public / QML API Impact
**Zero breaking changes** when `Theme.qml` exposes `property alias`es / thin forwarders for every existing property and function (including `resolveRustMessage` and `sidebar*` helpers).

### 18.5 Risk & Extraction Order
- **Risk:** Medium (touched by every QML file; must verify every single setting default, clamping range, and legacy migration with C++ unit tests!).
- **Order:** (1) Build `CSidebarPreferences` + unit tests, delegate `Theme.qml:723-847` to it → (2) Build `CAppPreferences` + exhaustive migration/clamping unit tests, replace `loadSettings()` and `on*Changed` with `property alias` bindings → (3) Normalize ordering in `Theme.qml`.

### 18.6 CMake & Test Updates
- Add `app_preferences.{hpp,cpp}` and `sidebar_preferences.{hpp,cpp}` to `loaf_core_lib` + register in `qml_types.hpp`.
- Add `CAppPreferencesTest` in `cpp/tests/` covering every default, clamp range, legacy migration (`lan`→`local`, `showNewTabWindowButtons`), and custom-tab CRUD.

---

## Global Recommended Execution Order for Phase 3

Execute strictly in dependency order, **one logical extraction per commit** (pure moves first; bug fixes and Phase 2 modern-C++ optimizations in separate subsequent commits):

1. **Foundation & Leaf C++ Splits (Low risk, break header couplings first):**
   - `fs/archive_entries` (breaks `archive_service` ↔ `file_pane_model` cycle)
   - `core/mount_uri_util` (decouples 5 modules from `trash_service`)
   - `desktop/portal_filter` → `portal_request_normalizer` → `portal_dbus_codec` (drops QtDBus from `file_pane_model.hpp` & all QML libs!)
   - `fs/file_entry.hpp` → `list_diff.hpp` → `file_classifier` → `file_filter` → `file_sorter`
   - `ui/quick_look_formatter` & `graphics/qr_encoder` + `sg_geometry_util.hpp`
2. **Mid-Layer Desktop & Network C++ Splits (Low–Medium risk):**
   - `network/smb_discovery` → `network_keyring`
   - `desktop/custom_icon_store`
   - `desktop/metadata_extractor` → `quick_look_provider`
   - `desktop/xdg_collections_store` → `xdg_user_dirs` → `desktop_app_registry` → `desktop_launcher` → `terminal_resolver`
   - `desktop/input_event_filter` → `clipboard_service` → `app_dbus_service`
   - `desktop/thumbnail_memory_cache` → `thumbnail_png_codec` → `external_thumbnailer_runner` → `thumbnail_disk_cache` → slim `thumbnail_provider`
   - *(Optional)* `core/admin_snapshot` → `visit_tracker`
3. **Core God-Class C++ Splits (Medium risk):**
   - `fs/grouped_rows_model` → `pane_location` → `entry_serializer` → `pane_selection` → `picker_filter` → `pane_data_loader` → remove dead `mDirSizeLane`/`mSelSizeLane`
   - `core/operation_tracker` → `share_controller` → `drive_controller` → `appearance_controller` → `app_launch_service` → `network_controller` → `places_controller` → `file_operations_controller`
4. **QML Extractions & C++ UI Controllers (Low → High risk):**
   - `PropertiesDialog.qml` (9 QML + `CPropertiesController`)
   - `PCView.qml` (5 QML + `CPcDashboardController`)
   - `PickerWindow.qml` (shared `PathBar.qml` + 3 QML + `CPickerController`)
   - `Theme.qml` (`CSidebarPreferences` + `CAppPreferences`)
   - `Sidebar.qml` (4 QML + `CSidebarModel`)
   - `main.qml` (10-step plan: `LazyOverlayLoader`s → leaf dialogs → `CContextMenuController` + menus → `CViewPrefsController` → `CSessionController` → toolbar/tabs/stage/shortcuts/overlays)
   - `FilePane.qml` (10 QML + `CListColumnsController` + C++ selection geometry)
