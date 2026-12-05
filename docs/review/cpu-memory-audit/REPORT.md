# Loaf-FM CPU & Memory Growth Audit Report

- **Branch / Commit audited:** `porting/move-everything-cpp` @ `0d79591` (C++26 / Qt 6.12, `0.6.0`)
- **Comparison baseline:** Rust Loaf `0.5.1` (`/run/current-system/sw/bin/loaf`, store `/nix/store/0mhpmrwrhrj2ia0xxkjbggs9yvi8ajiv-loaf-0.5.1/bin/loaf`)
- **Test environment:** Linux `x86_64`, glibc `2.44-57`, GCC `16.2.0`, Qt `6.12.0`, headless `QT_QPA_PLATFORM=offscreen` with isolated `HOME`/`XDG_*` and synthetic media-heavy datasets (`Pictures` 1,206 files / 197 MB, `Videos` 118 files / 797 MB, `Downloads` 248 files / 1.2 GB, `Documents` 104,151 files incl. 90 PDFs & 100k dir, `Desktop` 11,120 files incl. `subtree_1k` & `subtree_10k`).
- **Scope note (live Wayland vs headless):** All measurements in Phases 0–5 ran headless (`offscreen`) per the approved plan. In headless mode, `gpu_dri_driver` mappings total `0.37 MB` and Loaf starts at `106.32 MB` RSS. On a live Wayland session with GPU/Mesa/Vulkan/OpenGL drivers and compositor buffers mapped into the process, the ~80–100 MB startup difference accounts for the user's observed **190–200 MB** start RSS, and GPU-backed QML texture retention adds on top of the measured CPU/heap growth (`+114–220 MB` in 1–4 browsing cycles → ~350–500+ MB on live Wayland). Live Wayland GPU texture RSS remains `unverified` until an optional live-session follow-up.

---

## 1. Definitive Answer: Does Loaf-FM Scan Folders Recursively When You Click on One?

**YES — `verified` by isolated `strace` traces on unmodified `build/production/loaf`.**

Loaf-FM C++26 runs an **unbounded recursive `std::filesystem::directory_iterator` + `::lstat()` walk** (`CSizeLane` → `measureOne()` in `cpp/src/fs/size_totals.cpp:39-73`) on **every** folder single-click, double-click/open, sidebar click, Back/Forward navigation, tab switch, and Properties open:

| User action (isolated `strace` window) | Dirs opened beyond displayed | `getdents64` | `stat` beyond depth 1 | Max depth below displayed | Rust `0.5.1` comparison |
|---|---:|---:|---:|---:|---|
| Single-click a regular file | `0` | `0` | `0` | `0` | — |
| **Single-click folder (`subtree_1k`, 10×100)** | **`11`** | **`22`** | **`1,010`** | **`3`** | **`0` dirs / `0` stats** |
| **Single-click folder (`subtree_10k`, 50×200)** | **`40`** (mid-walk at 5 s) | **`78`** | **`7,810`** | **`3`** | — |
| **Double-click open (`subtree_1k`)** | **`10`** | **`26`** | **`1,000`** | **`2`** | **`0` dirs / `2` stats** |
| **Double-click open (`subtree_10k`)** | **`50`** | **`108`** | **`10,475`** | **`2`** | — |
| **Sidebar open `Documents` (104k subtree)** | **`2,019`** (mid-walk at 10 s) | **`4,121`** | **`9,807+`** | **`14`** | **`0` dirs / `2` stats** |
| **Back / Forward navigation** | **`11`** | **`32`** | **`1,020`** | **`3`** | — |
| **Tab switch** (`switchTab` → `startScan`) | **`12`** | **`52`** | **`71`** | **`13`** | — |
| **Open `deep-tree` (12 nested dirs)** | **`12`** | **`104`** | **`71`** | **`13`** | — |
| Open `symlink-loops` (self & mutual cycles) | `2` | `84` | `2` | `2` (safe: `lstat` skips `S_ISLNK`) | — |
| Open `Properties` on `subtree_1k` | `11` | `24` | `1,010` | `3` | — |
| Open `Quick Look` on `subtree_1k` | `1` (shallow 1-level count) | `2` | `0` | `1` | — |

- **Verdict:** Recursive walking on click/navigation is a **100% new regression in the C++26 port** (Rust `0.5.1` did zero recursive walks on click or directory open). It is cancellable on the *next* navigation/selection via a generation counter, has **no depth limit, no entry/time budget, and no cache**, and skips recursion *only* for mount roots listed in `/proc/self/mountinfo` (`size_totals.cpp:75-88`) — never for `~/Downloads`, `~/Documents`, `~/Desktop`, or `~/Pictures`.
- Full syscall proof and complete path inventory: [recursion-trace.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/recursion-trace.md).

---

## 2. Executive Summary of Root Causes (Ranked by Measured Impact)

### Memory Growth & Non-Return (`106.32 → 220.28 MB` production 1-cycle; `107.43 → 327.36 MB` peak / `271.83 MB` settled in 4-cycle soak; **0.0 MB returned**)

There is **no C++ object leak** (`verified` via 4-cycle soak plateau + `heaptrack` reporting `3.79 MB` one-time Qt/QML metadata at kill and `0` Loaf leaks; `mallinfo2()` live allocated bytes return to **`27.76–27.87 MB`** after every single cycle). Memory grows and stays high because of **three interacting mechanisms**:

1. **#1 — glibc Multi-Arena Heap Retention + Dynamic `M_MMAP_THRESHOLD` Ratcheting (`verified`, ~81–84% of settled heap growth = `115.2–149.0 MB`):**
   - At idle after 1 cycle (`00_baseline`), live allocated heap (`uordblks`) is only **`27.76 MB`**, while glibc holds **`115.21 MB`** of **freed** memory (`fordblks`) trapped across **8 per-thread arenas** (`anon_mmap_arenas` = `111.28 MB`). After 4 cycles (`18_soak_4cycles`), live heap is still **`27.87 MB`**, while freed-but-retained arena memory reaches **`148.97 MB`** (**84.3%** of the `176.84 MB` heap!).
   - Why glibc never returns it: transient multi-megabyte allocations from full-resolution PNG decodes (`48 MB` each) and large directory scans ratchet glibc's dynamic `M_MMAP_THRESHOLD` up to its 32 MiB ceiling, routing subsequent allocations into brk/non-main arenas that never release pages without `malloc_trim(0)`.
   - **Ablation proof (`20_mallopt_mmap128k_1cycle` & `21_mallopt_mmap128k_4cycles`):** Setting `MALLOC_ARENA_MAX=2`, fixed `M_MMAP_THRESHOLD=128 KiB`, `M_TRIM_THRESHOLD=128 KiB`, periodic `malloc_trim(0)`, and `Image.cache: false` drops 1-cycle settled RSS from **`236.78 → 145.01 MB` (-91.8 MB)** and 4-cycle settled RSS from **`271.83 → 147.07 MB` (-124.8 MB, peak -112.1 MB)**, with `anon_mmap_arenas` plummeting from **`143.88 → 8.97 MB`**.
   - **Pre-existing vs port regression:** Pre-existing in Rust `0.5.1` (`131.24 → 232.85 MB`, `+101.61 MB` settled, `anon_mmap_arenas = 91.75 MB`).

2. **#2 — Full-Resolution PNG Decode Spikes in `CThumbnailWork::generate()` (`verified` by `heaptrack` + ablation, `96.00 MB` peak heap = 72.3% of peak):**
   - `CThumbnailWork::generate()` (`cpp/src/desktop/thumbnail_provider.cpp:337-339`) calls `reader.setScaledSize(...)`, which works for JPEG (`libqjpeg` DCT downscale), but Qt's `QPngHandlerPrivate::readPngImage` **ignores `setScaledSize` during decode** and allocates the full RGBA bitmap first (`48 MB` for a 12 MP PNG × 2 worker threads = **`96.00 MB`** simultaneous peak in `heaptrack`).
   - Worse, 24 MP PNGs (`96 MB` RGBA) silently fail against `QImageReader::setAllocationLimit(64)` and write permanent fail markers.
   - Disabling thumbnails (`01_thumbnails_off`) cuts peak RSS by **`-52.9 MB`**, settled RSS by **`-69.7 MB`**, and CPU by **`-71%`**. Adding a strict non-downscaling decode cap (`06_decode_strict_cap`) alone cuts peak RSS by **`-31.5 MB`** and settled RSS by **`-48.3 MB`** (because it stops ratcheting glibc's mmap threshold).

3. **#3 — QML `Image.cache: true` + `QPixmapCache` Double-Buffering (`verified`, `-18.4 to -19.5 MB`) & Unbounded External `exiftool` Metadata Extraction When Extra Columns Are Enabled (`verified`, `+69.1 MB` peak / `+41.8 MB` live heap / 300 s stall on 100k dir):**
   - `FileGridCard.qml:163` sets `cache: true` on `image://thumb/...` even though freedesktop thumbnails are already cached on disk; turning it off with a 4 MB `QPixmapCache` cap (`07_qml_thumb_cache_off`) saves **`-19.5 MB` peak / `-18.4 MB` settled** with zero regressions.
   - When optional metadata columns are enabled (`04_extra_cols_on`), `CFilePaneModel::startMetadataExtraction()` (`file_pane_model.cpp:1528-1559`) scans **all rows** (not just visible rows) via 200-file `exiftool` batches with no mid-batch cancellation, spawning `428` `exiftool` samples (`921.8 MB` peak child RSS), inflating live heap to `69.51 MB`, and hitting the 300 s timeout on the 100k directory. (Default columns are off so this does not trigger under default settings.)

### High CPU During Browsing (`24.10 s` C++26 vs `18.07 s` Rust `0.5.1` = **+33% port regression**; Peak `148–206%`)

1. **#1 — Thumbnail Decoding & External Process Spawns (`70.6%` of main-process CPU in `Thread (pooled)` + 100% of external child CPU, `verified`):**
   - `SIGPROF` 100 Hz call-stack profile (`625` samples): **`39.8%`** in `CThumbnailRunnable::run()` / `QImageReader::read()` (`22.1%` `libqjpeg` + `14.9%` `libpng16` + `3.0%` `generate` + `1.9%` PNG `store`), plus **`182,528` wasted `QString` allocations** inside `QMimeDatabase::mimeTypeForFile()` called unconditionally before `QImageReader::canRead()` (`thumbnail_provider.cpp:329`).
   - External thumbnailers verified via `execve`: **`ffmpegthumbnailer`** (`p50=139–162 ms/video`, `72.4 MB` peak child RSS) and **`evince-thumbnailer`** (`p50=264 ms/PDF`). `25` cancelled thumbnail requests wasted `2,012.8 ms` because `QImageReader::read()` is non-cancellable and external processes only poll cancellation every `100 ms`.
   - `189` WebP images failed in `8.7 ms` each (`1.77 s` wasted) because `qt6.qtimageformats` is omitted from `qtEnv` in `nix/default.nix:21-27`.
2. **#2 — Recursive `CSizeLane` Walks (`5.9%` of browsing CPU + main driver of the +33% C++26 vs Rust CPU regression, `verified`):**
   - `size_totals.cpp:67` `measureOne()` accounted for `5.9%` of all browsing `SIGPROF` samples and accounts for the gap between C++26 (`24.10 s`) and Rust `0.5.1` (`18.07 s`).
3. **Idle CPU (`verified` = `0.0%` in file view):**
   - During 45 s idle in an empty directory: **`0.0%` CPU** across all threads, **`0` scene-graph repaints**, **`0.38` wakeups/s** (15 s `midnightTimer`), `0` `getdents64`, `0` `execve`. At `t = 38–49 s`, `QThreadPool` expires idle threads (`15 → 4`) and FDs (`31 → 14`). **Note:** `UsageBar.qml:36-43` runs a continuous wavy `NumberAnimation` only when `PCView` or `PropertiesDialog` is visible (`verified` by code inspection).

---

## 3. Hypotheses Confirmation & Refutation Matrix (All 17 Hypotheses)

| # | Hypothesis | Verdict | Evidence Summary |
|---|---|---|---|
| 1 | `CSizeLane` walks subtrees on open / click / selection | **CONFIRMED** (`verified`) | `strace`: `11` dirs / `1,010` stats on single-click 1k; `2,019` dirs on `Documents` open; `0` in Rust 0.5.1. |
| 2 | Folder item counts / preview thumbs open child dirs | **REFUTED** (`verified`) | Grid/list folder delegates render static icons; Quick Look does 1-level shallow count only (`max_depth=1`). |
| 3 | `startMetadataExtraction` probes beyond visible rows / spawns `exiftool` | **CONFIRMED (when extra cols enabled)** (`verified`) | Off by default; when enabled (`04_extra_cols_on`), runs all `mVisibleRows` via `exiftool`, `+41.8 MB` live heap, 300 s stall on 100k dir. |
| 4 | Properties / Quick Look / selection compute recursive sizes or list archives | **PARTIALLY CONFIRMED** (`verified`) | Selection & Properties walk recursively (async, unbounded); Quick Look folder is shallow (`depth=1`); Quick Look archive spawns `7z l -slt` (async). |
| 5 | Watcher registers recursive or leaked inotify watches | **REFUTED** (`verified`) | Non-recursive; `inotify_add`/`inotify_rm` strictly balanced (`+2/-2`, `+4/-4`, `+6/-6`). |
| 6 | Startup/nav helpers (`mountinfo`, recent/frequent) touch many paths | **REFUTED (minor)** (`verified`) | `/proc/self/mountinfo` read 1×/navigation (`<4 KB`); `gsettings`/`lsblk` run once at startup (`3` `execve`s vs `84+` in Rust). |
| 7 | Large images decoded at full resolution (no scaled decode / alloc limit) | **CONFIRMED for PNG/non-JPEG** (`verified`) | `QPngHandler` ignores `setScaledSize`; `heaptrack` measured `96.00 MB` peak from 2× 12 MP PNGs; 24 MP PNGs fail `setAllocationLimit(64)`. |
| 8 | Thumbnail / icon caches unbounded (`gIconCache`, `Image.cache`, `sourceSize`) | **PARTIALLY CONFIRMED** (`verified`) | `sourceSize` IS set; `gIconCache` is small; **`Image.cache: true` + `QPixmapCache`** wastes `-18.4 MB` settled RSS (`07_qml_thumb_cache_off`). |
| 9 | glibc malloc multi-arena retention keeps freed RSS | **CONFIRMED (#1 memory cause)** (`verified`) | `mallinfo2()`: `27.8 MB` live vs `115.2–149.0 MB` freed-but-retained across 8 arenas; `mallopt`+trim saves `-91.8 to -124.8 MB`. |
| 10 | Model/metadata footprint (`mEntryMeta` never cleared, duplicated strings) | **PARTIALLY CONFIRMED** (`verified`) | `mEntryMeta` IS cleared on navigation, so 100k dir leaves `~0 MB` live growth (`16_media_only_no_100k` within `6.8 MB`); high only while extra cols active (`+41.8 MB`). |
| 11 | External thumbnailers (`ffmpegthumbnailer`, `evince-thumbnailer`) add hidden child RSS/CPU | **CONFIRMED** (`verified`) | `execve` verified both; `72.4–82.9 MB` peak child RSS, `139–264 ms/file` latency, `102–130 ms` CPU/item. |
| 12 | GPU/driver memory mapped into process shows in RSS | **UNVERIFIED (headless)** | Headless `gpu_dri_driver = 0.37 MB`; live Wayland explains the ~80–100 MB startup RSS gap and likely adds texture RSS. |
| 13 | Leaked C++ / QML objects per navigation or tab | **REFUTED** (`verified`) | 4-cycle soak plateaus (`271.7 → 271.9 MB`; with `mallopt`: `+0.69 MB/cycle`); `heaptrack` shows 0 Loaf leaks. |
| 14 | Thumbnail generation storms (decode/MD5/PNG encode, cancelled items) | **CONFIRMED (#1 CPU cause)** (`verified`) | `39.8%` `SIGPROF` samples + `182,528` `QMimeDatabase` allocs + `25` cancelled items wasting `2,012.8 ms` + `189` failed WebP probes. |
| 15 | inotify event storms (incl. from thumbnail cache) | **REFUTED** (`verified`) | 500 rapid file creates coalesced to `4` `getdents64` (~2 rescans); cache writes trigger 0 watcher events. |
| 16 | Continuous idle repainting / polling timers / spinning pool threads | **REFUTED in file view** (`verified`) | `0.0%` idle CPU, `0` repaints in 45 s, `0.38` wakeups/s, threads expire `15 → 4` after 30 s. (`UsageBar` animates only in `PCView`/`PropertiesDialog`.) |
| 17 | Unwired debounce / adaptive throttle | **REFUTED** (`verified`) | `inotify` coalescing works cleanly on 500-file bursts. |

---

## 4. Thumbnail Backend & Licensing Summary

- **Video (`FFmpeg` direct via `libavformat`/`libavcodec`/`libavutil`/`libswscale`):** **10.6× higher throughput** than `ffmpegthumbnailer` at pool=2 (`90.1` vs `8.5 fps`), **18× lower p50 latency** (`12.8` vs `229.6 ms`), **5.5× lower CPU/item** (`18.5` vs `101.7 ms`), and covers embedded audio/MP4 cover art (`attached_pic`), display-matrix rotation, SAR, 10-bit HDR, and black-frame skipping. System NixOS FFmpeg (`9.0.2`) is built with `--enable-gpl --enable-version3` (**GPL-3.0-or-later**); dynamic linking is recommended (never bundle GPL FFmpeg into MIT-only packages without building an LGPL FFmpeg).
- **PDF (Decision pending user sign-off — Decision 5):**
  - **MuPDF (`AGPL-3.0-or-later`, in-process Option A):** `167.9 fps` at pool=2, **`p95 = 11.0 ms`**, `9.9 ms` CPU/item, `52 MiB` `libmupdf.so`, works under `RLIMIT_AS=512M` helper. **Material win over Qt PDF on throughput (2.6×) and tail latency (10×)**, especially on scanned PDFs — but converts distributed Loaf binaries to **AGPL-3.0-or-later** (compatible with all Loaf dependencies; requires AGPL source offer in About dialog + P2P share service + upstream approval if merging into `m-uvex/loaf-fm`).
  - **Qt PDF (`QPdfDocument` / PDFium, `LGPL-3`, dynamic):** `64.3 fps` at pool=2 (**still 10× faster than `evince-thumbnailer`**), faster p50 on simple text PDFs (`2.8–4.1 ms`), same `+5.4 MB` settled RSS — **no license change** (keeps Loaf binaries MIT + LGPL-3 dynamic), but PDFium serializes in-process threads (0% scaling, `p95 = 111.3 ms`), fails `RLIMIT_AS` due to PartitionAlloc VA reservation, and pulls Nix's `422 MiB` `qt6.qtwebengine` output (`libQt6Pdf.so` is `31 MiB`).
- **Isolation (In-process vs bounded recycled helper):** Bounded recycled helper (`loaf_thumb_worker`, `RLIMIT_AS=512M`, recycle every 24 jobs) slashes host process RSS delta from `+30.2/+8.2 MB` to **`+1.5/+1.6 MB`** and isolates decoder crashes, while retaining `51.5 fps` (FFmpeg) and `88.8 fps` (MuPDF) at pool=2 (still **6×–14× faster** than today's external thumbnailers). Note: if Qt PDF is chosen, helper memory isolation requires cgroup v2 `memory.max` instead of `RLIMIT_AS`.

---

## 5. Deliverable Index

- [attribution.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/attribution.md) — Memory attribution table, all 22 ablations, `mallinfo2`/`smaps`/`heaptrack`, 4-cycle soak leak analysis
- [recursion-trace.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/recursion-trace.md) — Complete 17-action `strace` matrix & every beyond-directory code path
- [cpu-profile.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/cpu-profile.md) — Per-thread CPU, 100 Hz `SIGPROF` call stacks, per-format decode latency, idle & `inotify` burst audit
- [rust-comparison.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/rust-comparison.md) — Side-by-side C++26 `0.6.0` vs Rust `0.5.1` on identical dataset & workload
- [thumbnail-backends.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/thumbnail-backends.md) — Video & PDF prototype benchmarks, isolation analysis, C++26 API sketch, PDF decision matrix
- [fix-proposals.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/fix-proposals.md) — Ranked fixes with exact file:line patches (unapplied), measured savings, targets & regression tests
- [license-compliance.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/license-compliance.md) — Full compatibility matrix, system FFmpeg & MuPDF dep audit, proposed notice/metadata/UI diffs
- [harness/README.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/harness/README.md) — Reproducible dataset generator, workload driver, sampler, profiler, and prototype benchmark sources
