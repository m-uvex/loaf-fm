# Phase 12 — Performance, Resource Use & Build-Time Benchmarks

**Test Host**: Linux x86_64, 4 CPU cores, 16 GiB RAM, GCC 16.2.0, Qt 6.12.0, `mold` 3.0.0, Ninja 1.13.2.  
**Isolation**: Every runtime benchmark ran in `/tmp/loaf-review-scratch/` with isolated `HOME`/`XDG_*` directories, `QT_QPA_PLATFORM=offscreen`, `QT_QUICK_CONTROLS_STYLE=Basic`, and zero concurrent CPU-heavy workloads.  
**Rust Baseline**: Installed system binary `/run/current-system/sw/bin/loaf` (`loaf 0.5.1`, commit `2afbca6`, `.loaf-wrapped` = 14 MiB).  
**C++26 Build**: Clean scratch `production` preset (`Release`, PCH ON, LTO ON, `contracts=ignore`, `19 MiB` unstripped / `13 MiB` stripped).

---

## 12.1 Rust 0.5.1 vs. C++26 Production — Runtime & Resource Comparison

| Metric | Rust 0.5.1 (`/run/current-system/sw/bin/loaf`) | C++26 Production (`build/production/loaf`) | Delta | Notes |
|---|---:|---:|---|---|
| **Stripped Binary Size** | `14.0 MiB` | **`13.0 MiB`** (`19 MiB` unstripped) | **-7.1%** | Both embed full QML + Phosphor fonts + translations |
| **Live RSS after 2s startup** | `127.6 MiB` (`130,628 KB`) | **`101.9 MiB`** (`104,304 KB`) | **-20.1%** | *Caveat: Rust loaded the 1k-file CLI dir; C++ ignored CLI dir (`F-BLK-06`). Harness opening 1k files stays ~104 MiB.* |
| **Anonymous Heap (`RssAnon`)** | `53.5 MiB` (`54,772 KB`) | **`30.2 MiB`** (`30,916 KB`) | **-43.6%** | Major reduction from removing Rust/tokio/cxx-qt runtime |
| **File-backed RSS (`RssFile`)** | `74.1 MiB` (`75,856 KB`) | **`66.2 MiB`** (`67,772 KB`) | **-10.7%** | — |
| **Startup Thread Count** | `11` | **`5`** | **-54.5%** | Drops to **`4`** after 30s `QThreadPool` idle expiry (S8) |
| **Startup Open FDs** | `22` | **`15`** (`14` in harness) | **-31.8%** | Drops to **`13`** after 30s idle expiry |
| **5s Post-Startup Idle CPU (`stat` ticks)** | `3 ticks` (`30 ms`) | `17 ticks` (`170 ms`) | **+140 ms** | Fresh-start RSS settled `104 → 114 MiB` during initial `lsblk`/trash scans; long-term 90s idle CPU in S8 was **2 ticks (0.02% CPU) visible** and **0 ticks (0.00% CPU) hidden** |
| **Startup Time to First Frame (C++ Prod)** | *Not directly instrumentable on wrapped binary* | **`486.3 – 506.1 ms`** (`QGuiApp` 18 ms, `bridge` +3 ms, `main.qml` +384 ms, `frameSwapped` +88 ms) | — | Dominated by `CLoafCore()` 2× synchronous `gsettings` subprocesses + QML tree load (1,017 QObjects) |

---

## 12.2 C++26 Production Core Operation Benchmarks

Measured via `soak_and_bench_harness` (production LTO build, tmpfs-backed `/tmp` scratch datasets):

| Benchmark | Measured Result | Notes / Comparison |
|---|---|---|
| **Directory Open — 1,000 files** | Pure scan: **`3.57 ms`** \| Full model + UI settle: **`109.64 ms`** | Fast; model settle includes QML signal + delegate creation |
| **Directory Open — 10,000 files** | Pure scan: **`37.72 ms`** \| Full model + UI settle: **`153.63 ms`** | Linear ~3.8 µs/entry scan (`CDirectoryScanner::scan`) |
| **Directory Open — 100,000 files** | Pure scan: **`366.73 ms`** \| Full model + UI settle: **`719.51 ms`** | **Sub-second 100k open**, but adds **+83.6 MiB** anon RSS that is not returned to OS (`F-HI-18`); Bookshelf/Grouped Grid modes trigger JS OOM (`F-HI-16`) |
| **100k-File Scroll (50× top-to-bottom model reads)** | **`252.0 ms`** total (`5.04 ms` / pass), `0 KB` RSS growth | Fast `data()` on `NameRole`/`SizeStrRole`/`DateGroupRole`/`CustomIconRole` in empty custom-icons store; note `CustomIconRole` still locks mutex + calls `stat()` when custom icons exist (`F-LOW-07`) |
| **10,000-File `inotify` Create + Delete Burst** | **`2,180 ms`** total (`1,079 ms` create → `peak=10,000`, `1,101 ms` delete → `end=0`) | Clean event convergence; `+12.5 MiB` allocator retention |
| **File Copy Throughput (128 MiB single file)** | **`43.62 ms`** → **`2,934.6 MB/s`** | Uses `copy_file_range()` zero-copy kernel path |
| **Search — 10,000-File Tree (filename)** | **`44.82 ms`** (`100` hits across 100×100 dirs) | Fast; note GUI-thread stall risk if any stale NFS/SMB mount exists (`F-HI-12`) |
| **Search — 10,000-File Tree (content grep)** | **`635.60 ms`** (`100` hits) | Allocates up to 16 MiB transiently per large file (`F-MED-01`/Phase 6) |
| **Thumbnails — 500 Cold 64×64 PNGs** | **`2,035.0 ms`** → **`245.7 thumbs/sec`** (2-thread bounded pool) | All 5,000 churn requests (with 50% cancel) completed cleanly (`15.72 s`) |

### GUI-Thread Stalls Verified via `strace -f -T`
Running `strace -f -e trace=execve -T` on `build/production/loaf --new-window /tmp/...` confirmed **3 eager subprocess spawns during startup**:
1. `execve(".../gsettings", ["gsettings", "get", "org.gnome.desktop.interface", "color-scheme"])` — **synchronous on GUI thread** inside `CLoafCore()`!
2. `execve(".../gsettings", ["gsettings", "get", "org.gnome.desktop.interface", "icon-theme"])` — **synchronous on GUI thread** inside `CLoafCore()`!
3. `execve(".../lsblk", ["lsblk", "-J", "-b", "-o", ...])` — async on `QThreadPool` at startup and repeated every 15s (`main.qml:1590`).

Additional synchronous GUI-thread stalls traced in code (`F-HI-12`): `CLoafCore::undo()`/`redo()`, `quick_look()` (FIFOs & sync archive list), `set_permissions()` (recursive chmod), `gioSetIcon` (up to 6s), `create_from_template()` (`copyTree`), and `load_places()`/`refresh_frequent_dirs()` (`exists()`/`is_directory()` on up to 200+ paths).

---

## 12.3 Build-Time Benchmarks & Verification of `docs/porting-notes.md` Claims

All builds measured cleanly in `/tmp/loaf-review-scratch/worktree` with `CCACHE_DISABLE=1` (except ASan which used an empty fresh `CCACHE_DIR`) on 4 cores:

| Build Configuration / Trigger | `docs/porting-notes.md` Claim | Actual Measured Time | Verdict |
|---|---:|---:|---|
| **Clean `debug` (PCH ON, 356 steps incl. 62 QML AOT + 23 tests)** | `47.47 s` *(called `debug-pch`)* | **`652.04 s`** (`10m 52s`) | **STALE / 13.7× slower than claimed** (`F-MED-11`: doc benchmark predates adding 62 QML files to `CMakeLists.txt`!) |
| **Clean `production` (Release, PCH ON, LTO, 241 steps, tests OFF)** | *(unreported)* | **`366.21 s`** (`6m 06s`) | Dominated by 62 QML AOT `.cpp` compiles + LTO |
| **Clean `asan` (ASan + UBSan + LSan + 23 tests, 356 steps)** | *(unreported)* | **`1,635.41 s`** (`27m 15s`) | Severe developer/CI drag caused by bundling QML AOT in `libloaf_backend.a` |
| **Incremental `debug`: `touch cpp/src/core/loaf_core.cpp` (all targets)** | `2.27 s` | **`31.48 s`** (29 steps: relinks `loaf` + 23 tests) | **STALE / 13.9× slower** (linking 24 binaries) |
| **Incremental `debug --target loaf`: `touch qml/Toast.qml`** | *(unreported)* | **`12.98 s`** (8 steps) | Properly regenerates qmlcache & relinks |
| **Incremental `debug --target loaf`: `touch shaders/rounded_image.frag`** | *(unreported)* | **`4.11 s`** (6 steps) | Properly re-bakes `.qsb` & relinks |
| **Incremental `debug --target loaf`: `touch cpp/src/graphics/qr_code_item.hpp`** | *(unreported)* | **`16.23 s`** (9 steps) | Properly runs `moc`/`qmltyperegistrar` & relinks |
| **Incremental `debug --target loaf`: `touch cpp/pch/loaf_pch.hpp`** | *(unreported)* | **`396.30 s`** (106 steps) | Properly invalidates & rebuilds PCH + all consumers |
| **Controlled 10-file C++ Backend Compile (1 core): No PCH** | — | **`189.93 s`** (`18.99 s`/file) | — |
| **Controlled 10-file C++ Backend Compile (1 core): With PCH** | — | **`146.27 s`** (`14.63 s`/file) + `13.15 s` PCH gen = **`159.42 s`** | **Verified real PCH win: 23.0% faster per C++ TU** (16.1% net win across just 10 files) |

### Summary of Documented Claims That Do Not Hold
1. `docs/porting-notes.md:34-38` (`47.47 s` clean / `2.27 s` incremental, preset `debug-pch`) is obsolete by an order of magnitude and references a non-existent preset (`F-MED-11`).
2. `docs/perf-benchmark.md` is entirely untouched from the Rust era (`cargo build --release`, `src/listing.rs`, `src/pane.rs`, `F-MED-15`).
3. `README.md:34` ("ahead-of-time QML compilation") is currently defeated by 4,144 `[compiler]` failures (`F-HI-21`).
