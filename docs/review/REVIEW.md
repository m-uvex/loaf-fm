# Loaf C++26 / Qt 6.12 / QML / GLSL Port — Adversarial Review Summary

- **Review Date**: 2026-12-05
- **Reviewed Revision**: Branch `porting/move-everything-cpp` (`2538496` + uncommitted working tree)
- **Rust Baseline**: `main` branch (`2afbca6`, installed binary `/run/current-system/sw/bin/loaf` — `loaf 0.5.1`)
- **Toolchain**: GCC 16.2.0 (`-std=c++26 -freflection -fcontracts`), Qt 6.12.0, CMake 4.5.0, Ninja 1.13.2, `qsb`/`qmllint`/`qmlformat` 6.12.0, `clang-format`/`clang-tidy` 21.1.8 (4 cores, 16 GiB RAM, Linux x86_64)
- **Architecture Note**: Contrary to the original hybrid design, the repository is **CMake-only** (`CMakeLists.txt` + `CMakePresets.json`, no Meson) and uses GCC 16 `-fanalyzer` instead of `.clang-tidy` (documented in `docs/porting-notes.md:7-8`). External wallpaper/palette watchers (Caelestia, Noctalia, pywal, Matugen, `kdeglobals`, etc.) were intentionally removed by user directive in favor of `$XDG_CONFIG_HOME/loaf/colors.json`.

---

## Overall Verdict: **NOT READY**

The port demonstrates genuine engineering wins — **20% lower baseline RSS** (`101.9 MiB` vs. `127.6 MiB`), **44% less baseline anonymous heap** (`30.2 MiB` vs. `53.5 MiB`), **55% fewer startup threads** (`5` vs. `11`), **13 MiB** stripped production binary (vs. `14 MiB` Rust), **23/23 ASan+UBSan+LSan unit tests passing**, **2,935 MB/s** 128 MiB file copy, and clean `QAbstractItemModelTester` compliance under rapid bursts.

However, the port is **not ready to ship or merge to `main`**. Adversarial tracing and live execution uncovered **12 blockers** and **22 high-severity defects**, including data-loss bugs in core file operations, critical security flaws in P2P sharing and portal D-Bus, broken CLI/Portal/`FileManager1`/font-scaling/Quick-Look integrations, broken CI (`-Werror` and `all_qmllint`), broken `DESTDIR` install, five Rust 0.5.1 upgrade-breaking config/IPC changes, entire advertised subsystems left as dead code or empty stubs, and severe QML god-component/lazy-loading defects.

### Finding Counts by Severity (62 Deduplicated Findings)

| Severity | Count | Key Themes |
|---|---:|---|
| **Blocker** | **12** | Data loss (`copyTree` on `EEXIST`, cross-FS `movePath` deleting special files), empty-stack `undo()`/`redo()` crash, 24 cross-thread `QPointer` UAF sites, P2P share auth bypass/header injection/GUI OOM, ignored CLI paths, 1.6× blown-up font bug, 100% broken XDG Portal file filtering, broken `FileManager1` URI decoding, broken CI (`-Werror` + `all_qmllint` exit 255), broken `--prefix /usr` install & `install.sh`, missing `WheelEventFilter` / broken paste-as-link / broken admin mode |
| **High** | **22** | Uncaught `std::filesystem` exceptions (permanent `CSizeLane` livelock), `static QMimeDatabase` + `test_size_totals` TSan races, shutdown/thread-pool starvation, `CFolderWatcher` fd-close-before-`QSocketNotifier` + dropped `IN_Q_OVERFLOW`, archive path traversal / root setuid tar / missing `--force-local`, portal `UnregisterTree` DoS, non-`fsync` `0644`/`0666` `writeAtomic()`, `fnmatchGlob` ReDoS, `CUndoStack` permanent delete + GUI block, synchronous startup `gsettings`/bookmark stalls, stubbed MTP/Games/KDE Connect/rclone/Self-Update/SMB, 5 Rust 0.5.1 upgrade breaks, 100k-dir Bookshelf/Grouped-Grid OOM, +56 MiB / +3,988 QObject `PCView`+`SettingsView` retention, +83.6 MiB unreturned 100k-dir heap, shader premultiplied-alpha & `live: false` texture bugs, broken QML AOT (`4,144` `[compiler]` failures) & a11y, inaccurate test traceability + 2 surviving mutations |
| **Medium** | **18** | Pane UX/metadata regressions, cancel-signal & numeric UB edge cases, settings write race & corrupt-file wipe, session crash loss, locale-dependent `udisksctl`, eager `--portal`/`OperationsPanel`/`LoafSelect`, god-component QML files (`main.qml` 5,625L, `FilePane.qml` 3,233L) & 21 duplicate clusters, 62 QML AOT files bundled in `libloaf_backend.a` (652s clean / 1,635s ASan), C++/QML rule violations & `.qmllint.ini` blind spots, Flatpak/packaging/dep gaps, 22+ Rust/Cargo remnants, C++26 portability & doc errors, C++ god-classes |
| **Low** | **7** | Orphan `LoafCard.qml` / 4 unused `.frag` shaders / `ThroughputGraph`, obsolete Qt 6.4 `SideRoundedRect`, doc inaccuracies, `Qt6::Svg`/PCH/m3shapes build hygiene, test sleeps & host dependence, render-thread micro-allocations, `data()` per-row `stat()` |
| **Nit** | **3** | Non-past-tense QML signals (`InlineRename`), stale `.rs` comments & v0.2.0 packaging relics, immortal `CNativeBridge` static allocation |

---

## Top 10 Risks

1. **Data loss in core file ops (`F-BLK-01`, `F-BLK-02`, `F-HI-11`)**: `copyTree()` calls `removeTree(dst)` even when `dst` already existed (`EEXIST`), wiping pre-existing user files; cross-FS `movePath()` silently destroys FIFOs/sockets/devices; `CUndoStack` permanently `removeTree`s `SUndoCopy` targets without checking edits.
2. **Process crashes & memory corruption under normal use (`F-BLK-03`, `F-BLK-04`, `F-HI-01`, `F-HI-04`)**: Empty-stack `undo()`/`redo()` aborts via `contract_assert` (UB in production); 24 `QtConcurrent::run` sites dereference thread-unsafe `QPointer`s across threads; uncaught `std::filesystem::filesystem_error` aborts GUI or livelocks `CSizeLane`; `CFolderWatcher` closes `mInotifyFd` before `~QSocketNotifier()`.
3. **Critical security holes (`F-BLK-05`, `F-HI-05`, `F-HI-06`, `F-HI-07`)**: `CShareService` uses non-constant-time substring auth (prefix bypass), allows HTTP response splitting, reads plaintext `sharePassword` from `0644`/`0666` `config.json`, and `file.readAll()` OOMs the GUI thread; `CArchiveService::extractMember()` allows `/etc/passwd` path traversal and root `tar` preserves setuid/owner; `CPortalService::finishRequest()` allows `unregisterObject("/", UnregisterTree)` DoS; `CCustomIconStore` deletes arbitrary `/` paths from `config.json`.
4. **Core desktop integration regressions (`F-BLK-06`, `F-BLK-07`, `F-BLK-08`, `F-BLK-09`, `F-BLK-12`)**: CLI paths are ignored (`QVariantMap` vs `QStringList`), UI fonts are blown up to `1.6×` (`fontWeight=400` passed as scale factor), XDG Portal file filters hide **every** non-directory file (live-reproduced), `FileManager1` never decodes `file://` URIs, and `WheelEventFilter` is missing (breaking Space Quick Look, Ctrl+Scroll zoom, smooth scroll, external RMB drop).
5. **Rust 0.5.1 upgrade data loss & silent feature drop (`F-HI-13`, `F-HI-14`)**: Upgrading from Rust 0.5.1 loses sidebar place order/hidden state (`placesConfig`), custom PC name (`pcName`), legacy `smbProfiles`, and cross-version clipboard compatibility; MTP, Games/Bookshelf, KDE Connect, rclone, Self-Update, SMB discovery/connect, and live language switch are stubbed or unwired dead code.
6. **Memory retention & 100k-dir OOM traps (`F-HI-16`, `F-HI-17`, `F-HI-18`)**: Bookshelf/Grouped Grid call `JSON.parse(items_json_slice(0, item_count))` + unvirtualized `Repeater` (3.5M QQuickItems on 100k dirs); opening `PCView` + `SettingsView` retains **+3,988 QObjects / +1,619 QQuickItems / +56 MiB RSS** forever (with hidden 60fps `UsageBar` shader animations); 100k-dir anon RSS (**+83.6 MiB**) is not returned to OS on navigating away; thumbnail disk cache, `gIconCache`, `mEntryMeta`, and expired `mActiveShares` are unbounded.
7. **Broken CI, packaging & build scalability (`F-BLK-10`, `F-BLK-11`, `F-MED-11`)**: CI fails on `-Wshadow` (`-Werror`), `all_qmllint` (2,477 diagnostics, exit 255), and `actions/checkout@v7`; `cmake --install --prefix /usr` hardcodes `/usr/local/bin/loaf`; `install.sh --system` is broken and falls back to `cargo`; bundling 62 QML AOT `.cpp` files in `libloaf_backend.a` causes 652s clean debug / 1,635s ASan builds.
8. **QML monoliths & defeated AOT compilation (`F-HI-21`, `F-MED-10`)**: `main.qml` (5,625L) and `FilePane.qml` (3,233L) carry 10–12 responsibilities each; 60/63 QML files omit `pragma ComponentBehavior: Bound`, use 209 `property var`s and 2,431 unqualified lookups, triggering **4,144** hidden `qmlsc` `[compiler]` failures.
9. **Shader & rendering defects (`F-HI-19`)**: `circular_progress.frag` violates premultiplied alpha; `RoundedImage` freezes/stretches textures (`live: false`); `QT_QUICK_BACKEND=software` breaks if `lowPowerSetting === "off"`; `MaterialShapes::get()` has an unsynchronized static map race across multi-window render threads.
10. **False test/doc confidence (`F-HI-22`, `F-MED-16`)**: `docs/porting-notes.md` inaccurately claims `"186 / 186 ported & passing"` and stale `47.47s` build times; a trivially-true portal filter test hid `F-BLK-08`; 2 of 5 mutation spot-checks (`M3`, `M5`) survived undetected.

---

## Per-Phase Scorecard

| Phase | Area | Grade | Summary |
|---|---|---|---|
| **0** | Baseline, Builds, Sanitizers & Lint | **FAIL** | Debug (652s, 1 warn) & Prod (366s, 1 warn, 13 MiB stripped) build; 23/23 Debug & ASan/UBSan/LSan tests pass; **CI fails** on `-Wshadow` (`-Werror`) & `all_qmllint` (2,477 errors/warns, exit 255); 56/63 QML fail `qmlformat`; TSan caught real data race in `test_size_totals.cpp:179-188`. |
| **1** | Parity vs. Rust Baseline (`2afbca6`) | **FAIL** | Local scan/fsops/search/apps/icons/thumbnails strong, but 8 blockers (CLI, font 1.6×, portal filter, FileManager1, WheelEventFilter, link, share, admin), 5 upgrade-breaking config/IPC changes, and 6 stubbed/missing subsystems. |
| **2** | Test Migration & Mutation Audit | **FAIL** | Rust has 167 tests (not 186); 5/6 `theme.rs` tests dropped/replaced; 2 trivially-true tests; 2/5 mutations survived (`M3`, `M5`); 0 tests on `CShareService`/`CNativeBridge`/`CThumbnailProvider`/async `CLoafCore`; 9 legacy `tests/check-*.py` still call `cargo`. |
| **3** | Rules Compliance | **FAIL** | Clean on `cpp/src` Qt source headers (except 4 `<QtConcurrent/...>`), `qmlRegisterType`, `Q_PROPERTY NOTIFY`, `using namespace std`, `malloc`/`free`; fails heavily on UI-thread blocking, `cpp/m3shapes` `<Q...>`/`m_*`, 35 single-line braced `if`s, QML `ComponentBehavior: Bound` (60/63), `property var` (209), inline `Component` > 30L (19), and `.qmllint.ini` blind spots. |
| **4** | C++ Correctness & Thread Safety | **FAIL** | Empty-stack `contract_assert` crash, 24 cross-thread `QPointer` UAFs, `static QMimeDatabase` race, uncaught `std::filesystem` exceptions (`CSizeLane` livelock), no shutdown `waitForDone()`, numeric UB. |
| **5** | Model & UI-State Correctness | **WARN/FAIL** | `QAbstractItemModelTester` PASSED fatal stress bursts; however `fnmatchGlob` has exponential ReDoS, `startMetadataExtraction` lacks generation guard, `Mtp` omitted, `CUndoStack` blocks UI & loses partial ops, session loses state on crash. |
| **6** | Feature & Security Deep Dives | **FAIL** | Verified data loss (`copyTree` on `EEXIST`, cross-FS special files), P2P share auth/header/OOM holes, archive traversal & root tar setuid, portal `UnregisterTree` DoS, non-`fsync` `0644`/`0666` `writeAtomic()`, `strace`-confirmed archive password NOT in `argv` (PASS). |
| **7** | QML, Shaders & Rendering | **FAIL** | All 7 `.qsb` targets baked cleanly (`GLSL 100es/120/150, HLSL 50, MSL 12`), 0 runtime errors in basic offscreen/software smoke; fails on 4 orphaned shaders, `circular_progress` premul alpha, `RoundedImage` `live: false`, `MaterialShapes` render-thread race, missing `geometryChange()`, broken keyboard a11y. |
| **8** | Lazy Loading, Lifetime & Memory | **FAIL** | Good startup RSS (`102 MiB`, -20% vs Rust) & split-pane teardown (`live_CFilePaneModel=1`), clean S1/S5/S6/S7; fails on startup 2× `gsettings` + bookmark `stat()`, never-unloaded `PCView` + `SettingsView` `warmTimer` (+56 MiB / +3,988 QObjects), hidden 60fps `UsageBar`, 100k-dir Bookshelf/Grouped-Grid OOM, unreturned +83.6 MiB heap, unbounded disk/icon/meta caches, `CFolderWatcher` fd teardown order. |
| **9** | QML Component Decomposition | **FAIL** | Top 3 files (`main.qml`, `FilePane.qml`, `PCView.qml`) = 41.8% of all QML (24,543L); 21 duplicate/diverged clusters; 15 clear C++ extraction targets; leaf→feature violations; complete sub-module (`Loaf.*`) target tree & work packages delivered in `qml-decomposition.md`. |
| **10** | Build System, Packaging & CI | **FAIL** | Incremental triggers (QML/shader/header/PCH) work reliably & PCH saves 23% per C++ TU; fails on `DESTDIR` `--prefix /usr` D-Bus `Exec=`, `install.sh`, `loaf-run`, Nix→non-Nix `patchelf` packaging, Flatpak, undeclared deps, CI, 22+ Rust remnants, and bundled QML AOT compile cost. |
| **11** | C++26 Usage Audit | **WARN** | Reflection properly isolated from `moc` and contract predicates are pure; however GCC 16+ hard lock serves only 2 reflection sites (1 test-only) & 5 `contract_assert`s (0 `pre`/`post`), and `docs/porting-notes.md` overstates usage (`pre`/`post`, `std::inplace_vector`, `QNetworkAccessManager`). |
| **12** | Performance & Resource Use | **PASS/WARN** | Strong wins over Rust 0.5.1 on baseline RSS (-20%), anon heap (-44%), threads (-55%), binary size (-7%), fast 1k–100k scan (`3.6` / `37.7` / `366.7 ms`) & 128 MiB copy (`2,935 MB/s`); regressions on startup `gsettings` stalls, higher 5s idle CPU (`17` vs `3` ticks on fresh start), 652s clean build, and 100k-dir heap retention. |
| **13** | C++ Maintainability & Docs | **FAIL** | Clean header cycles (0) & zero stale `TODO`s in `cpp/src`; fails on god-classes (`CLoafCore` 2,236L, `CDesktopIntegration` 1,453L), 5 unwired dead-code services, pervasive helper duplication (`toLowerCopy` ×9), and extensive doc inaccuracies. |

---

## Areas Reviewed With No Findings

- **Archive password CLI hygiene**: Verified live via `strace -f -e trace=execve` on `CArchiveServiceTest` — passwords are delivered via stdin only and never appear in `argv`/`/proc/<pid>/cmdline`.
- **`CDriveManager::unlock()` passphrase hygiene**: Passphrase delivered via `/dev/stdin`, never `argv`/env/logs; `CNetworkService::keyringAttributes()` never stores passwords in attributes.
- **Qt Quick Scene Graph ownership in `CSelectionOverlayItem` & `CThroughputGraphItem`**: Proper `QSGNode::OwnsGeometry`/`OwnsMaterial`, no GUI-thread QSG mutations.
- **`CFilePaneModel` incremental row-range invariants**: Passed `QAbstractItemModelTester` (`FailureReportingMode::Fatal`) across rapid insert/remove/rename/sort/filter/hidden bursts.
- **`CDirectoryScanner::naturalCmp()` & `diffImpl()`**: Verified strict total ordering and valid inclusive `[first, last]` diff bounds.
- **`moc` / C++26 isolation**: Zero reflection or contract syntax inside `moc`-processed headers; all 5 `contract_assert` predicates are side-effect-free.
- **C++ header cycles, `using namespace std`, `malloc`/`free`, `qmlRegisterType`, `Q_PROPERTY NOTIFY`, uninitialized header primitives**: Zero violations across `cpp/src/`.
- **`SMtpLocation::parse()` & `desktop/mime_matcher.cpp`**: Properly reject `.`, `..`, `/`, `\0`, `?`, `#`; clean standalone logic.
- **Zero remnants of `Quickshell`, `Qt5Compat`, and `qmlformat-rs`** anywhere in the repo.
- **64-bit progress math** (`CProgressMonitor`, `CNetworkService::computeUsage()`): Uses `uint64_t` and `double` cleanly without 32-bit truncation.

---

## What Could Not Be Verified (and Why)

1. **`heaptrack` / `valgrind massif` / `perf` flamegraphs**: None of `heaptrack`, `valgrind`, or `perf` are installed on the host. Substituted `/proc/<pid>/status` (`VmRSS`/`RssAnon`/`RssFile`/`Threads`), `/proc/<pid>/fd`, `/proc/<pid>/stat` CPU ticks, LeakSanitizer (`asan`), `strace -f -T`, and instrumented live `QObject`/`QQuickItem` counters.
2. **Real GPU compositor rendering / VRAM / live Wayland HiDPI frame-time pacing**: Executed under `QT_QPA_PLATFORM=offscreen` (Qt Quick software backend in headless sandbox). Actual Vulkan/OpenGL shader compilation, batch counts, overdraw (`QSG_VISUALIZE`), and 60/120Hz scroll frame times on hardware GPU require a desktop Wayland session.
3. **Full 30+ minute idle soak**: Per user approval, scaled Scenario 8 to a 3-minute high-frequency idle soak (90s visible + 90s hidden, sampled every 15s).
4. **Full `nix build` from dirty working tree & real Flatpak/DEB/RPM distro installs**: Verified `nix flake show`/`nix eval` and staged `DESTDIR` install + `ldd`; did not run an external VM/container distro install or uncached network Flatpak build.
5. **Live hardware UDisks2 LUKS unlock, physical MTP phone, real SMB server, and live `cloudflared` tunnel**: Audited statically and via unit tests without external network/hardware targets.

---

## Deliverable Index

1. [REVIEW.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/REVIEW.md) — This executive summary, verdict, top 10 risks, scorecard, clean areas, and unverified scope.
2. [findings.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/findings.md) — All 62 deduplicated findings with evidence, impact, fixes, and verification status.
3. [lazy-loading-and-memory.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/lazy-loading-and-memory.md) — Heavy-component inventory, startup timeline, cache table, 8-scenario soak results, lifetime traces, and target policies.
4. [qml-decomposition.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/qml-decomposition.md) — 63-file QML metrics table + re-runnable script, responsibility & duplicate clusters, per-candidate C++/QML extraction plans, over-fragmentation guard, `Loaf.*` sub-module target tree, and work packages.
5. [parity-matrix.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/parity-matrix.md) — Module-by-module parity matrix vs. Rust `2afbca6` + Rust 0.5.1 data-migration test results.
6. [test-audit.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/test-audit.md) — Exact 167-vs-188 traceability reconciliation, 5 mutation spot-check results, hermeticity audit, and high-risk coverage gaps.
7. [rule-violations.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/rule-violations.md) — Per-rule counts, representative locations, `.qmllint.ini` blind spots, and re-runnable audit commands.
8. [perf-results.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/perf-results.md) — Benchmark methodology, raw numbers, Rust 0.5.1 vs. C++26 comparison, build/PCH timings, and `docs/porting-notes.md` claim verification.
9. [fix-plan.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/fix-plan.md) — Ordered, PR-sized work packages grouped by theme with effort estimates and dependencies.
