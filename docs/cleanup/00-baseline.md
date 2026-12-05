# Phase 0 — Baseline Measurements (No Code Changes)

All measurements below were recorded on the unmodified repository before any cleanup edits.

---

## 1. Environment & Tooling Inventory

| Component | Version / Status |
|---|---|
| **OS / Hardware** | Linux x86_64, 4 CPU cores, 16 GiB RAM |
| **Compiler** | `g++ (GCC) 16.2.0` (`-std=c++26 -freflection -fcontracts`, `-lstdc++exp`) |
| **Qt** | Qt `6.12.0` (`qtbase`, `qtdeclarative`, `qttools`, `qtshadertools`) |
| **Build System** | **CMake `4.5.0` + Ninja `1.13.2` + `mold` `3.0.0`** *(no Meson build exists in this repository)* |
| **Static Analysis / Linters** | `clang-tidy` `21.1.8` *(no `.clang-tidy` file in repo)*; `qmllint` `6.12.0`; `clang-format` `21.1.8`; `qmlformat` `6.12.0`; GCC `-fanalyzer` (`analyzer` preset). **`clazy` / `clazy-standalone` are NOT installed** in this environment. |
| **Profilers** | `perf` and `heaptrack` are **not installed** in this environment (runtime performance verification in Phase 3 will use `QElapsedTimer` harnesses + `/proc/<pid>/status` RSS/heap sampling). |

---

## 2. Clean Build Times (With & Without PCH) & Compiler Warnings

All clean builds ran in isolated `/tmp` build directories with `CCACHE_DISABLE=1` and `-j 4`.

### Full Application Builds

| Configuration | Preset Equivalent | Targets | Wall Time | Warnings |
|---|---|---|---:|---:|
| **Debug + PCH (Full)** | `debug` (`LOAF_ENABLE_TESTS=ON`, `contracts=enforce`) | `ALL` (590 steps: `loaf` + 69 QML AOT + 25 tests) | **781.55 s** (`13m 01.6s`) | **0** |
| **Release + PCH (Full)** | `production` (`LTO=ON`, `LOAF_ENABLE_TESTS=OFF`, `contracts=ignore`) | `ALL` (`loaf` + 69 QML AOT + LTO) | **380.63 s** (`6m 20.6s`) | **0** |

### Controlled 4-Way PCH Benchmark (`loaf_core_lib` — All C++ Backend TUs)

| Configuration | Target | Wall Time | PCH Delta | Warnings |
|---|---|---:|---:|---:|
| **Debug + PCH** | `loaf_core_lib` (41 steps) | **189.29 s** | **-24.9%** (`-62.92 s`) | **0** |
| **Debug — No PCH** | `loaf_core_lib` (41 steps) | **252.21 s** | baseline | **0** |
| **Release + PCH** (`LTO=ON`, `contracts=ignore`) | `loaf_core_lib` (41 steps) | **70.92 s** | **-43.1%** (`-53.64 s`) | **0** |
| **Release — No PCH** (`LTO=ON`, `contracts=ignore`) | `loaf_core_lib` (41 steps) | **124.56 s** | baseline | **0** |

> **Key takeaway:** Precompiled headers (`cpp/pch/loaf_pch.hpp`) deliver a verified **24.9% speedup in Debug** and **43.1% speedup in Release** on the C++ backend. Full clean builds are dominated by the 69 QML AOT `.cpp` compilation units (and 25 test binaries in Debug).

---

## 3. Test Suite, Formatting & Static Analysis Baseline

| Check | Result | Details |
|---|---|---|
| **Qt Test Suite (`ctest --preset debug`)** | **25 / 25 PASSED (100%)** | `10.68 s` (existing `build/debug`) / `11.41 s` (fresh clean `debug-pch`). |
| **`format_check` (`clang-format`)** | **PASS (exit 0)** | Zero formatting violations across `cpp/`. |
| **`qml_format_check` (`qmlformat`)** | **PASS (exit 0)** | Zero formatting violations across `qml/`. |
| **`clang-tidy` 21.1.8 (raw `build/debug`)** | **Blocked by GCC 16 flags & `.gch`** | Fails on `-freflection`, `-fcontracts`, `-fcontract-evaluation-semantic=enforce`, and GCC `.gch` PCH. |
| **`clang-tidy` 21.1.8 (filtered no-PCH `compile_commands.json`, default checks)** | **34 / 36 `.cpp` parsed OK — 0 warnings** | 2 files unparseable by Clang 21 due to GCC 16 C++26 syntax: `cpp/src/core/message.cpp:48` (`template for` reflection) and `cpp/src/fs/directory_scanner.cpp:386` (`contract_assert`). |
| **`clazy` / `clazy-standalone`** | **Not installed** | Unavailable in this Nix dev shell; cannot run until added to environment. |
| **GCC `-fanalyzer` (`loaf_core_lib`, No-PCH)** | **0 warnings** (23/41 TUs); **OOM-killed at `-j 4`** | Running 4 parallel `-fanalyzer` jobs on 16 GiB RAM triggers kernel OOM kill (`cc1plus`) on the 2,000-line god-files (`loaf_core.cpp`, `file_pane_model.cpp`). Use `-j 1` or `-j 2` for `-fanalyzer` runs. |
| **`qmllint` 6.12.0 (`.qmllint.ini`, all 69 QML files)** | **2,261 errors, 3,908 warnings** | Predominantly `UnqualifiedAccess=error` (missing `pragma ComponentBehavior: Bound` and unqualified `theme`/`window`/`core` reads) and `[compiler]` AOT warnings. Top offenders: `PCView.qml` (183E/294W), `PropertiesDialog.qml` (156E/358W), `FilePane.qml` (155E/271W), `FileGridCard.qml` (136E/96W), `AppearanceTab.qml` (125E/76W), `Sidebar.qml` (76E/121W), `main.qml` (64E/134W), `PickerWindow.qml` (43E/34W), `Theme.qml` (6E/19W). |

---

## 4. Per-File Line Counts

- **C++ (`cpp/src/`)**: **23,564 lines** across 75 files.
- **QML (`qml/`)**: **27,727 lines** across 69 files.

### Target C++ Files (Priority Order)

| File | `.cpp` LOC | `.hpp` LOC | Total LOC |
|---|---:|---:|---:|
| `cpp/src/fs/file_pane_model` | 2,086 | 486 | 2,572 |
| `cpp/src/core/loaf_core` | 2,084 | 350 | 2,434 |
| `cpp/src/desktop/desktop_integration` | 1,460 | 142 | 1,602 |
| `cpp/src/desktop/thumbnail_provider` | 1,083 | 62 | 1,145 |
| `cpp/src/fs/directory_scanner` | 950 | 157 | 1,107 |
| `cpp/src/desktop/portal_service` | 930 | 172 | 1,102 |
| `cpp/src/network/network_service` | 809 | 108 | 917 |
| `cpp/src/desktop/native_bridge` | 797 | 145 | 942 |
| `cpp/src/desktop/file_info_provider` | 793 | 71 | 864 |
| `cpp/src/desktop/icon_resolver` | 790 | 63 | 853 |
| `cpp/src/fs/archive_service` | 630 | 55 | 685 |
| `cpp/src/network/mtp_service` | 602 | 70 | 672 |
| `cpp/src/fs/trash_service` | 565 | 47 | 612 |
| `cpp/src/desktop/drive_manager` | 551 | 61 | 612 |
| `cpp/src/desktop/theme_engine` | 487 | 39 | 526 |
| `cpp/src/core/settings_store` | 487 | 51 | 538 |

### Remaining C++ Files (`cpp/src/`)

| File | `.cpp` LOC | `.hpp` LOC |
|---|---:|---:|
| `cpp/src/fs/file_operation_runner` | 428 | 43 |
| `cpp/src/network/share_service` | 427 | 89 |
| `cpp/src/core/util` | 348 | 85 |
| `cpp/src/desktop/ffmpeg_thumbnail_renderer` | 338 | 17 |
| `cpp/src/ui/loaf_format` | 332 | 32 |
| `cpp/src/core/startup` | 331 | 49 |
| `cpp/src/fs/size_totals` | 308 | 77 |
| `cpp/src/core/core_helpers` | 275 | 45 |
| `cpp/src/core/undo_stack` | 274 | 83 |
| `cpp/src/ui/keymap_registry` | 242 | 51 |
| `cpp/src/ui/theme_palette` | 225 | 29 |
| `cpp/src/graphics/qr_code_item` | 222 | 73 |
| `cpp/src/ui/batch_rename_model` | 221 | 75 |
| `cpp/src/fs/folder_watcher` | 199 | 80 |
| `cpp/src/fs/search_service` | 154 | 26 |
| `cpp/src/desktop/mupdf_thumbnail_renderer` | 150 | 22 |
| `cpp/src/core/message` | 144 | 257 |
| `cpp/src/graphics/selection_overlay_item` | 134 | 52 |
| `cpp/src/main.cpp` | 116 | — |
| `cpp/src/qml_types.hpp` | — | 96 |
| `cpp/src/core/gui_dispatcher.hpp` | — | 68 |
| `cpp/src/core/error.hpp` | — | 46 |
| `cpp/src/core/reflection_util.hpp` | — | 36 |
| `cpp/src/desktop/thumbnail_renderer.hpp` | — | 34 |
| `cpp/src/desktop/mime_matcher` | 26 | 22 |

### Target QML Files

| File | LOC | `qmllint` Errors | `qmllint` Warnings |
|---|---:|---:|---:|
| `qml/main.qml` | 7,166 | 64 | 134 |
| `qml/filepane/FilePane.qml` | 2,698 | 155 | 271 |
| `qml/app/PCView.qml` | 1,459 | 183 | 294 |
| `qml/dialogs/PropertiesDialog.qml` | 1,360 | 156 | 358 |
| `qml/app/Sidebar.qml` | 1,152 | 76 | 121 |
| `qml/app/PickerWindow.qml` | 1,035 | 43 | 34 |
| `qml/theme/Theme.qml` | 938 | 6 | 19 |
| *(Subtotal — 7 target files)* | **15,808** *(57.0% of all QML)* | 683 | 1,231 |

---

## 5. Longest-Function & Cyclomatic-Complexity Hotspots

*(Cyclomatic complexity `CC` estimated as `1 + control_branches + boolean_short_circuits + ternaries`.)*

### C++ Hotspots

| File | Top Hotspots (Function — Lines — LOC — Approx. CC) |
|---|---|
| `fs/file_pane_model.cpp` | `startScan` (L1852–2023, 172 L, CC ~32); `updateLocationProperties` (L1753–1850, 98 L, CC ~30); `apply_view_prefs` (L1063–1133, 71 L, CC ~42); `CGroupedRowsModel::rebuild` (L390–441, 52 L, CC ~7); `clear_entries` (L1166–1216, 51 L, CC ~10); `set_picker_rules` (L1618–1662, 45 L, CC ~19); `data` (L636–668, 33 L, CC ~30) |
| `core/loaf_core.cpp` | `transfer` (L838–931, 94 L, CC ~29); `buildStandardAndBookmarkPlaces` (L447–527, 81 L, CC ~11); `load_places` (L531–586, 56 L, CC ~9); `loadNetworkProfiles` (L2024–2070, 47 L, CC ~19); `CLoafCore::CLoafCore` (L186–232, 47 L, CC ~5); `refresh_smb_discovery` (L1736–1779, 44 L, CC ~11) |
| `desktop/desktop_integration.cpp` | `parseDesktopFile` (L528–604, 77 L, CC ~21); `defaultPlaces` (L1119–1188, 70 L, CC ~15); `resolveDesktopTerminalWith` (L335–390, 56 L, CC ~19); `setDefaultIn` (L792–845, 54 L, CC ~18); `defaultForIn` (L663–712, 50 L, CC ~20); `expandExec` (L847–890, 44 L, CC ~25) |
| `desktop/thumbnail_provider.cpp` | `CThumbnailWork::generate` (L740–837, 98 L, CC ~33); `CThumbnailWork::produce` (L649–738, 90 L, CC ~26); `runStreamingPngRead` (L334–408, 75 L, CC ~23); `readCachedPngBody` (L472–531, 60 L, CC ~25); `loadThumbnailers` (L73–116, 44 L, CC ~17); `evictCache` (L1042–1081, 40 L, CC ~10) |
| `fs/directory_scanner.cpp` | `classify` (L451–557, 107 L, CC ~6); `scan` (L591–658, 68 L, CC ~17); `diffImpl` (L322–380, 59 L, CC ~19); `parseSizeFilter` (L245–302, 58 L, CC ~34); `compareIntraBucket` (L166–217, 52 L, CC ~23); `naturalCmp` (L676–711, 36 L, CC ~19) |
| `desktop/portal_service.cpp` | `normalizeRequest` (L419–512, 94 L, CC ~28); `globMatch` (L236–304, 69 L, CC ~29); `buildRequestJson` (L630–679, 50 L, CC ~17); `fileUriToPath` (L351–394, 44 L, CC ~19); `globExtension` (L47–86, 40 L, CC ~26); `resultsFromJson` (L681–720, 40 L, CC ~13) |
| `network/network_service.cpp` | `buildUri` (L209–267, 59 L, CC ~24); `mountProfile` (L742–794, 53 L, CC ~23); `findMountPoint` (L610–657, 48 L, CC ~26); `discoverSmbServers` (L699–740, 42 L, CC ~16); `addFoundServer` (L104–141, 38 L, CC ~17) |
| `desktop/native_bridge.cpp` | `CInputEventFilter::eventFilter` (L207–282, 76 L, CC ~32); `refreshClipboardCache` (L540–599, 60 L, CC ~15); `configureStartup` (L365–412, 48 L, CC ~11); `computeChecksums` (L673–711, 39 L, CC ~8) |
| `desktop/file_info_provider.cpp` | `extractBatch` (L660–791, 132 L, CC ~58); `itemInfo` (L372–489, 118 L, CC ~38); `quickLook` (L263–357, 95 L, CC ~23); `setPermissions` (L491–561, 71 L, CC ~28); `previewLanguage` (L188–225, 38 L, CC ~70) |
| `desktop/icon_resolver.cpp` | `parseIndex` (L320–388, 69 L, CC ~18); `resolve` (L477–526, 50 L, CC ~14); `detectSystemTheme` (L170–210, 41 L, CC ~14); `CCustomIconStore::setSpec` (L658–695, 38 L, CC ~10); `lookupIn` (L101–133, 33 L, CC ~15) |
| `fs/archive_service.cpp` | `compress` (L283–375, 93 L, CC ~29); `runTool` (L212–281, 70 L, CC ~18); `extractMember` (L466–534, 69 L, CC ~24); `parse7zListing` (L110–164, 55 L, CC ~21); `extractSafely` (L536–588, 53 L, CC ~12) |
| `network/mtp_service.cpp` | `listLocation` (L466–563, 98 L, CC ~16); `SMtpLocation::parse` (L105–159, 55 L, CC ~24); `decodeEntries` (L228–276, 49 L, CC ~17); `downloadToTemp` (L565–600, 36 L, CC ~10) |
| `fs/trash_service.cpp` | `listIn` (L416–473, 58 L, CC ~16); `emptyIn` (L510–555, 46 L, CC ~15); `trash` (L370–410, 41 L, CC ~12); `reserveInfo` (L152–191, 40 L, CC ~11); `decodePath` (L244–275, 32 L, CC ~12) |
| `desktop/drive_manager.cpp` | `walkBlock` (L121–208, 88 L, CC ~26); `parseMtpDevices` (L366–413, 48 L, CC ~8); `runUdisks` (L272–308, 37 L, CC ~11); `parseLsblk` (L330–364, 35 L, CC ~18) |
| `desktop/theme_engine.cpp` | `normalizeWallpaperColors` (L337–470, 134 L, CC ~22); `parseHex` (L265–295, 31 L, CC ~14); `darkFromGtkSettings` (L202–230, 29 L, CC ~14); `darkFromPortal` (L175–200, 26 L, CC ~9) |
| `core/settings_store.cpp` | `parseAdminSnapshot` (L343–392, 50 L, CC ~19); `filterAdminSettings` (L431–471, 41 L, CC ~16); `filterLocalPlacesJson` (L394–429, 36 L, CC ~23); `buildAdminSnapshot` (L310–341, 32 L, CC ~10) |

### QML Hotspots

| File | Longest JS Functions & Largest Inline Subtrees |
|---|---|
| `qml/main.qml` (7,166 L) | Functions: `openItemMenu` (L4011–4436, 426 L), `placeMenu.showFor` (L5029–5241, 213 L), `openEmptyMenu` (L4438–4623, 186 L), `viewMenu.openViewMenu` (L5545–5673, 129 L), `openDriveContextMenu` (L5327–5417, 91 L). Subtrees: Top Toolbar (L2049–2916, 868 L), `customizePlacesLoader` (L5928–6672, 745 L), `tabStrip` (L3039–3389, 351 L), `customizeContextMenuDialogLoader` (L6817–7165, 349 L). |
| `qml/filepane/FilePane.qml` (2,698 L) | Functions: `selectionCanvas.baseRect` (L1040–1162, 123 L), `selectionCanvas.visibleIndices` (L1165–1248, 84 L), `listBgMouse.updateBand` (L2074–2148, 75 L), `selectionCanvas.buildListLayout` (L949–1000, 52 L). Subtrees: `listViewLoader` (L1806–2534, 729 L), `selectionCanvas` (L748–1249, 502 L), `gridViewLoader` (L1298–1556, 259 L), `groupedListViewLoader` (L1558–1804, 247 L). |
| `qml/app/PCView.qml` (1,459 L) | Functions: `driveMenuModel` (L409–487, 79 L), `remoteMenuModel` (L510–568, 59 L), `remoteItems` (L221–275, 55 L). Subtrees: section `Repeater` delegate (L903–1342, 440 L — instantiates all 6 sections hidden per delegate!), `customizePanel` (L749–901, 153 L), Hero header (L600–746, 147 L). |
| `qml/dialogs/PropertiesDialog.qml` (1,360 L) | Functions: `tabs` (L172–211, 40 L), `showFor` (L47–73, 27 L). Subtrees: Hero card (L387–628, 242 L), `permissionsTabComp` (L895–1068, 174 L), inline primitives (L213–384, 172 L), `overviewTabComp` (L674–813, 140 L), `storageTabComp` (L1218–1347, 130 L). |
| `qml/app/Sidebar.qml` (1,152 L) | Functions: `rebuildEntries` (L55–226, 172 L), `updateHighlight` (L396–438, 43 L). Subtrees: `RailButton` (L898–1151, 254 L), `placeList` (L637–829, 193 L), `headerToggleItem` (L487–633, 147 L), `selectionHighlight` (L347–457, 111 L). |
| `qml/app/PickerWindow.qml` (1,035 L) | Functions: `acceptRequest` (L289–373, 85 L), `Component.onCompleted` (L137–192, 56 L), `Keys.onPressed` (L390–434, 45 L), `updateSaveExtension` (L57–89, 33 L). Subtrees: Nav toolbar (L478–806, 329 L), Footer (L863–979, 117 L). |
| `qml/theme/Theme.qml` (938 L) | Functions: `loadSettings` (L488–721, 234 L), `addCustomTabItem` (L806–831, 26 L), `resolveRustMessage` (L204–226, 23 L). Blocks: Font loaders + helpers (L236–365, 130 L), Sidebar CRUD (L723–847, 125 L), `on*Changed` persistence (L854–937, 84 L). |
