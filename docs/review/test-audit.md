# Phase 2 — Test Migration & Mutation Audit

**Rust Baseline**: `main` branch (`2afbca6`, 167 `#[test]` functions across 29 files, 0 `#[tokio::test]`, 0 `tests/*.rs`)  
**C++ Port**: `cpp/tests/test_*.cpp` (23 Qt Test executables, **188** test cases = 191 private slots minus 3 `_data()` helper slots)

---

## 2.1 Traceability Reconciliation (`docs/porting-notes.md` Discrepancy)

`docs/porting-notes.md:40-50` claims **"186 / 186 ported & passing — 100%" (`186 ported + 2 new C++ tests`)**. Direct inspection proves this claim is **inaccurate**:

1. Rust baseline `2afbca6` contains **167** unit tests, **not 186**.
2. `docs/porting-notes.md:45` claims `CThemeEngineTest (6)` when `cpp/tests/test_theme_engine.cpp:19-24` has only **4** test slots — **5 of 6 `src/theme.rs` tests were dropped/replaced** when external wallpaper extractors were removed (`+3` simpler replacements = net `-2`).
3. `docs/porting-notes.md:46` sums Slice 3 as `36`, whereas `16 + 6 + 1 + 9 + 5 = 37`.
4. Exact accounting (`167 → 188`, `+21`): `-5` dropped/replaced `theme.rs` tests (`+3` new `colors.json` tests) + `+23` new tests added post-`2afbca6` (`CSettingsStoreTest` +6, `CSizeTotalsTest` +9, `CLoafCoreTest` +3, `CNetworkServiceTest` +2, `CFilePaneModelTest` +1, `CCoreSkeletonTest` +2).

### Module-by-Module Traceability Table

| Rust Module (`2afbca6`) | Rust `#[test]` | C++ Test File (`cpp/tests/`) | C++ Slots | Audit Verdict |
|---|---:|---|---:|---|
| `main.rs` | 8 | `test_application_startup.cpp` | 8 | Ported faithfully |
| *(post-`2afbca6` `state.rs`)* | 0 | `test_settings_store.cpp` | 6 | New (admin snapshot) |
| `theme.rs` | **6** | `test_theme_engine.cpp` | **4** | **5 of 6 dropped/replaced** (user removed external watchers; docs falsely claims 6) |
| `util.rs` (9) + `message.rs` (1) | 10 | `test_message_and_util.cpp` | 10 | Ported (+1 `_data`) |
| `listing.rs` | 16 | `test_directory_scanner.cpp` | 16 | Ported faithfully (**M1 KILLED**) |
| `pane.rs` | 5 | `test_file_pane_model.cpp` | 6 | **1 trivially-true test** (`L54-64` missed `F-BLK-08`); **M4 KILLED** |
| `watcher.rs` | 1 | `test_folder_watcher.cpp` | 1 | 1.9s wall-clock sleeps; **M5 SURVIVED** |
| *(post-`2afbca6` `size_totals.rs`)* | 0 | `test_size_totals.cpp` | 9 | New; **TSan caught real stack `cv` race** (`L179-188`, `F-HI-02`) |
| `native.rs` | 5 | `test_native_and_shapes.cpp` | 5 | **Weakened** (`M3Shapes` dropped bbox `[-0.05, 1.05]` & 4 morph `t` steps) |
| `fsops.rs` | 8 | `test_file_operations.cpp` | 8 | Ported (+1 `_data`); **M2 KILLED** |
| `trash.rs` | 6 | `test_trash_service.cpp` | 6 | Non-RAII `setenv`; **M3 SURVIVED** |
| `core.rs` | 9 | `test_loaf_core.cpp` | 11 | 1 moved to archive; `undoRedoRenameAndCopyCycle` only tests `Rename` |
| `archive.rs` | 6 | `test_archive_service.cpp` | 7 | Has `QSKIP` (`L66`) & silent skip (`L114-115`) |
| `search.rs` | 1 | `test_search_service.cpp` | 1 | Ported |
| `apps.rs` (9) + `xdg.rs` (3) | 12 | `test_desktop_integration.cpp` | 12 | Ported (50ms polling sleep loop) |
| `icons.rs` (4) + `custom_icons.rs` (1) | 5 | `test_icon_resolver.cpp` | 5 | Reads host `/usr/share/icons` & `$HOME/.config` |
| `drives.rs` | 8 | `test_drive_manager.cpp` | 8 | **1 trivially-true test** (`listsThisMachine`: `QVERIFY(true)`) |
| `info.rs` (3) + `metadata.rs` (1) | 4 | `test_file_info_provider.cpp` | 4 | Ported |
| `portal/{uri,filters,request}.rs` | 25 | `test_portal_service.cpp` | 25 | Pure parsers only (no D-Bus or `CFilePaneModel` integration) |
| `smb.rs` (13) + `network.rs` (6) + `rclone.rs` (2) | 21 | `test_network_service.cpp` | 23 | Tests dead SMB/rclone parsers unwired in `CLoafCore` |
| `mtp.rs` (4) + `mtp_ops.rs` (4) | 8 | `test_mtp_service.cpp` | 8 | **Tests 100% dead code** (`CMtpService` has 0 prod callers) |
| `selfupdate.rs` | 3 | `test_self_update.cpp` | 3 | **Tests 100% dead code** (`CSelfUpdateService` has 0 prod callers) |
| *(new)* | 0 | `test_core_skeleton.cpp` | 2 | New (+1 `_data`); reads real `$HOME` |
| **TOTAL** | **167** | **23 targets** | **188** | **Not "186 / 186"** |

### Legacy Cargo-Era Test Files Remaining (`F-MED-15`)
All **9 UI/integration tests in `tests/`** (`check-admin-settings.py`, `check-date-groups.py`, `check-devices-sidebar.py`, `check-mtp-devices.py`, `check-sidebar-highlight.py`, `check-submenu-effects.py`, `check-tab-drops.py`, `check-tab-reorder.py`, `portal-close-stress.sh`) plus `scripts/test_dev_loaf.py` still default to `target/debug/loaf` and instruct `cargo build`, and none are wired into CTest.

---

## 2.2 Mutation Spot-Check Results (Executed in Scratch Worktree)

All 5 mutations were applied one at a time in `/tmp/loaf-review-scratch/worktree/`, verified to compile cleanly against the target Qt Test binary, executed, and reverted:

| ID | Target File & Line | Mutated Defect | Test Binary | Outcome | Analysis |
|---|---|---|---|---|---|
| **M1** | `cpp/src/fs/directory_scanner.cpp:563` | Off-by-one / cap `scan()` at 2 entries (`if (out.size() < 2)`) | `CDirectoryScannerTest` | **KILLED** | `FAIL! : scansRealFolder() 'secret != nullptr' returned FALSE` — scanner tests properly assert full entry presence. |
| **M2** | `cpp/src/fs/file_operation_runner.cpp:213` | Skip `removeTree(dst)` cleanup when `copyTree()` is cancelled | `CFileOperationsTest` | **KILLED** | `FAIL! : cancelledCopyLeavesNothingBehind() '!std::filesystem::exists(d / "dst")'` — cancel cleanup is actively tested. *(Note: test did not catch `F-BLK-01`, where `removeTree(dst)` wrongly deletes a pre-existing `dst` on `EEXIST`!)* |
| **M3** | `cpp/src/fs/trash_service.cpp:372` | Skip `encodePath(shownPath)` when writing `.trashinfo` (`Path=` raw unencoded) | `CTrashServiceTest` | **SURVIVED** | **Gap confirmed**: `CTrashServiceTest` unit-tests `encodePath()`/`decodePath()` in isolation, but never trashes a file containing spaces or `%` and verifies the written `.trashinfo` `Path=` line! |
| **M4** | `cpp/src/fs/file_pane_model.cpp:1223` | Drop `emit dataChanged(idx, idx);` in `applyVisibleDiff()` | `CFilePaneModelTest` | **KILLED** | `FAIL! : incrementalDiffEmitsGranularSignals()` — granular `dataChanged` emission is verified. |
| **M5** | `cpp/src/fs/folder_watcher.cpp` (`unwatch`) | Skip `::inotify_rm_watch(...)` so old directory watches leak | `CFolderWatcherTest` | **SURVIVED** | **Gap confirmed**: `CFolderWatcherTest` only watches one temp dir once; it never calls `unwatch()` or switches to a second dir and asserts mutations in the first dir emit 0 signals. |

---

## 2.3 Weakened, Trivially-True, Skipped & Non-Hermetic Tests

1. **Trivially-true portal filter test (`cpp/tests/test_file_pane_model.cpp:54-64`)**: `directoriesRemainVisibleUnderPortalGlobFilter` hardcodes `entry.isDir = true` and asserts `entry.isDir || fnmatchGlob("*.bin", ...)` without ever calling `CFilePaneModel::set_picker_rules()` — directly allowing blocker `F-BLK-08` to ship undetected.
2. **Trivially-true drive test (`cpp/tests/test_drive_manager.cpp:158-162`)**: `listsThisMachine` calls `CDriveManager::list()`, `Q_UNUSED(drives)`, `QVERIFY(true)`.
3. **Weakened `M3Shapes` test (`cpp/tests/test_native_and_shapes.cpp:41-50`)**: Dropped `[-0.05, 1.05]` bounding-box and min-span checks and only tests `t = 0.5F` instead of `{0.0, 0.25, 0.5, 0.75, 1.0}`.
4. **Misnamed undo test (`cpp/tests/test_loaf_core.cpp:163-185`)**: `undoRedoRenameAndCopyCycle` tests ONLY `SUndoRename` (zero coverage of Copy, Move, Create, Trash, partial failure, or empty-stack `undo()`).
5. **`QSKIP` / silent skip (`cpp/tests/test_archive_service.cpp:66, 114-115`)**: Skips 7z encrypted test and silently skips zip `extractMember` if `7z` is absent.
6. **Hermeticity failures**:
   - **Wall-clock sleeps**: `test_folder_watcher.cpp:30-44` (`1.9 s` of `QTest::qWait`), `test_desktop_integration.cpp:407` (50 ms polling sleep), `test_theme_engine.cpp:81` (`spy.wait(1500)`).
   - **Non-RAII env mutation**: `test_trash_service.cpp:85, 121` (`setenv`/`unsetenv` clobbers pre-existing `XDG_DATA_HOME` and leaks on failure), `test_theme_engine.cpp:67-89`.
   - **Real host / `$HOME` dependence**: `test_core_skeleton.cpp:14` and `test_file_pane_model.cpp:85` read real `$XDG_CONFIG_HOME/loaf/config.json`, `$HOME`, and session D-Bus; `test_icon_resolver.cpp:46-55` scans real `/usr/share/icons`; `test_drive_manager.cpp:158` runs real `lsblk`.
   - **TSan data race in test code**: `test_size_totals.cpp:179-188` (`pthread_cond_destroy` vs. `pthread_cond_broadcast`, `F-HI-02`).

---

## 2.4 Critical Coverage Gaps

| High-Risk Area | Current Coverage | Required Tests |
|---|---|---|
| **Lifetime & Teardown** | **0 tests** | Tab/split-pane close while `startScan`/`startMetadataExtraction`/`CSizeLane` run; `CLoafCore` destruction with active transfers/archives/shares; `CFolderWatcher` `unwatch()` + directory switch + destructor under ASan/TSan. |
| **`CShareService`** | **0 tests** | Constant-time HTTP auth (incl. prefix/substring attacks), `\r\n` filename header-splitting rejection, >100 MiB streaming without RAM spike, FIFO rejection, per-minute rate limit reset, expiry cleanup & `cloudflared` shutdown. |
| **`CNativeBridge`** | **0 tests** | `takePendingOpen` shape vs. QML, `setApplicationFont(family, weight)`, `FileManager1` `file://` URI decoding, clipboard round-trip, `computeChecksums` cancellation & FIFO guard, `languagesJson`. |
| **`CThumbnailProvider`** | **0 tests** | Concurrent 2-thread generation under TSan (`QMimeDatabase` race), fail markers, oversized malicious image rejection, cancellation, destroy-then-recreate (`gShutdown`). |
| **`CFilePaneModel` Runtime** | 1 real + 1 trivial | `set_picker_rules` with actual `portal::SFilter` JSON (glob + MIME), `QAbstractItemModelTester` stress bursts, rapid nav cancellation + metadata generation guard, Trash/Recent/Starred/Search/Archive/MTP views. |
| **`CFileOperationRunner` & `CUndoStack`** | Basic copy/move & rename-only undo | `copyTree` on existing `dst` (`EEXIST` must NOT delete `dst`!), cross-FS special file rejection, symlink `isInside` loop, `SUndoCopy`/`SUndoMove`/`SUndoTrash`, cyclic batch rename undo, empty-stack `undo()`/`redo()`. |
| **`CArchiveService` Security** | Basic compress/extract | `extractMember` absolute/`..` traversal rejection, zip-slip symlink escape rejection, `:` filename (`--force-local`), decompression bomb cap, `NeedPassword` → `password_required`. |
| **`CTrashService`** | Local files only | Trashing filenames with spaces/`%` (kill M3), trashing symlinks on external mounts, `ENOSPC` `.trashinfo` rollback, `emptyIn` partial failure retention. |
