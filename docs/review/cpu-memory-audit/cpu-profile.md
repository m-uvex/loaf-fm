# CPU Profile, Idle Behavior & Event-Storm Audit

**Key findings (`verified`):**
1. **Browsing CPU is dominated by thumbnail decoding (`70.6%` of main-process CPU in `Thread (pooled)` + 100% of external `ffmpegthumbnailer`/`evince-thumbnailer` CPU)**, with **`CSizeLane` recursive folder walks** adding `5.9%` of browsing samples (and causing the entire **+33% CPU regression** vs Rust `0.5.1`).
2. **Idle CPU in the file view is `0.0%`** across all threads, with **`0` repaints in 45 s** and **`0.38` wakeups/s** (refutes Hypothesis 16).
3. **`inotify` coalesces 500 rapid file creations into ~2 rescans (`4` `getdents64`)** and ignores thumbnail cache writes (refutes Hypotheses 15 & 17).

---

## 1. Per-Thread CPU Breakdown During Media Browsing (`p3_cpu/cpu_summary.json`)

Measured over a 63 s run: 18 s active media browsing (`Pictures` → `Videos` → `Documents/PDFs` → `Desktop/subtree_10k`) followed by 45 s idle in an empty directory.

| Thread Group | Total CPU (s) | Share of Main Process | Peak CPU (%) | Idle Avg CPU (%) (45 s) | Notes |
|---|---:|---:|---:|---:|---|
| **`Thread (pooled)`** | **`5.25`** | **`70.6%`** | **`62.0%` / thread** | **`0.0%`** | Thumbnail workers + `CSizeLane` + `CDirectoryScanner` |
| **`loaf` (GUI / main)** | **`1.90`** | **`25.5%`** | `26.0%` | **`0.0%`** | QML scene graph, delegate instantiation, model updates |
| `QQmlThread` | `0.10` | `1.3%` | `10.0%` | `0.0%` | QML component loader |
| `QQuickPixmapReader` | `0.06` | `0.8%` | `2.0%` | `0.0%` | Async image delivery |
| `QDBusConnection` | `0.00` | `0.0%` | `0.0%` | `0.0%` | Idle D-Bus listener |
| **Whole process** | **`7.44`** | `100%` | **`152.0%`** | **`0.0%`** | Plus external child CPU (`ffmpegthumbnailer`: 12 samples, `evince-thumbnailer`: 2 samples; `48.13 MB` peak child RSS) |

---

## 2. Call-Stack CPU Profile During Browsing (100 Hz `SIGPROF` + `addr2line`)

**Profiler note:** `perf record` (both attach `-p` and direct child execution with `task-clock:u` / `cycles:u`) was blocked on this host by `kernel.perf_event_paranoid = 2` without `CAP_PERFMON`. To obtain accurate symbolized call stacks without elevated privileges, we injected a lightweight 100 Hz `ITIMER_PROF` `LD_PRELOAD` stack sampler (`harness/sigprof_sampler.cpp`, `backtrace()` inside `SIGPROF` handler across all threads) against `build-profile/loaf` (`-O2 -g -fno-omit-frame-pointer`) and resolved all addresses via `addr2line`. Total captured samples: **`625`** (`p3_cpu/sigprof_report.txt`).

| Inclusive Share | Samples | Symbolized Function / Stack | Source |
|---:|---:|---|---|
| **`39.8%`** | `249` | `loaf::CThumbnailRunnable::run()` → `CThumbnailWork::produce()` | `cpp/src/desktop/thumbnail_provider.cpp:489` |
| ↳ `37.0%` | `231` | `QImageReader::read()` via `CThumbnailWork::generate()` | `cpp/src/desktop/thumbnail_provider.cpp:339` |
| ↳ `22.1%` | `138` | `libqjpeg.so` → `jpeg_read_scanlines` (`libjpeg-turbo`) | JPEG DCT scaled decode |
| ↳ **`14.9%`** | `93` | **`libpng16.so` → `png_read_image` / `png_read_row`** | **Full-res PNG decode (no downscale-on-decode)** |
| ↳ `3.0%` | `19` | `CThumbnailWork::generate()` overhead (`QMimeDatabase`, setup) | `cpp/src/desktop/thumbnail_provider.cpp:328-346` |
| ↳ `1.9%` | `12` | `CThumbnailWork::store()` (`QImage::save` PNG encode) | `cpp/src/desktop/thumbnail_provider.cpp:399` |
| **`5.9%`** | `37` | **`loaf::(anonymous)::measureOne()` / `measureDetailed()`** | **`cpp/src/fs/size_totals.cpp:67` (recursive `lstat` + `getdents64`)** |
| `~25.5%` | ~159 | Qt Quick / QML main-thread scene graph & layout (`libQt6Quick`, `libQt6Qml`) | Offscreen software rendering + delegate updates |

*Note:* External child CPU (`ffmpegthumbnailer` and `evince-thumbnailer`) runs in separate processes and is **not** included in the `625` in-process `SIGPROF` samples; see Section 3 and [thumbnail-backends.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/thumbnail-backends.md) for external child CPU (`101.7–168.8 ms` CPU/item).

---

## 3. Per-Format Thumbnail Cost & Cancellation Waste (`00_baseline/thumb_stats.csv`)

Instrumented across all **`1,446`** thumbnail requests in `00_baseline` (cold freedesktop cache):

| Extension | Decode Method | Count | p50 (ms) | p95 (ms) | Max (ms) | Total Worker Time (ms) | Finding |
|---|---|---:|---:|---:|---:|---:|---|
| `jpg` | `qimagereader_scaled` | `1,016` | `14.5` | `26.9` | `63.4` | `16,220.1` | Fast (`libqjpeg` DCT downscale works). |
| **`mp4`** | **`external_thumbnailer`** | `77` | **`139.0`** | **`171.8`** | `173.2` | `10,893.6` | Spawns `ffmpegthumbnailer` per file. |
| **`pdf`** | **`external_thumbnailer`** | `38` | **`264.3`** | **`291.1`** | `294.8` | `9,876.3` | Spawns `evince-thumbnailer` per file. |
| **`png`** | **`qimagereader_full`** | `65` | **`39.6`** | **`152.0`** | `185.6` | `3,332.4` | Full-res decode (48 MB/image); 24 MP PNGs fail 64 MB cap. |
| **`mkv`** | **`external_thumbnailer`** | `19` | **`162.4`** | **`177.8`** | `177.8` | `3,118.4` | Spawns `ffmpegthumbnailer` per file. |
| **`webm`** | **`external_thumbnailer`** | `15` | **`145.0`** | **`174.8`** | `174.8` | `2,213.6` | Spawns `ffmpegthumbnailer` per file. |
| **`webp`** | **`failed`** | `189` | `8.7` | `12.5` | `30.4` | **`1,772.7`** | **`qt6.qtimageformats` missing from `nix/default.nix:qtEnv`!** Every WebP wastes 8.7 ms + writes fail marker. |
| `pdf` | `failed` / `none` | `13` | `185–207` | `219` | `219` | `2,324.7` | Encrypted / corrupt PDFs still spawn `evince-thumbnailer` (~200 ms each). |
| `jpg`/`png`/`mp4`/`mkv` | `failed` / `none` | `14` | `15–118` | — | `118.3` | `756.8` | Corrupt media files. |

### Cancellation Waste
- **`25`** requests were cancelled mid-flight during fast scrolling/navigation, wasting **`2,012.8 ms`** of worker thread time (`thumbnail_provider.cpp:365-372` polls `stopped()` only every `100 ms` during `QProcess::waitForFinished`, and `QImageReader::read()` cannot be interrupted once started).
- **Wasted `QMimeDatabase` probing:** Calling `mimeDb.mimeTypeForFile(info)` before `QImageReader::canRead()` (`thumbnail_provider.cpp:329`) caused `182,528` `QString::fromLatin1` allocations in `heaptrack`. Moving `mimeTypeForFile` below `if (reader.canRead())` eliminates it completely for all supported images.

---

## 4. Idle Behavior Audit (45 s Idle Window — Refutes Hypothesis 16)

Measured in `p3_cpu/` after navigating back to an empty directory and waiting `45 s`:

- **CPU usage:** **`0.0%`** across every thread (`loaf`, `Thread (pooled)`, `QQmlThread`, `QQuickPixmapReader`, `QDBusConnection`).
- **Scene-graph repaints (`QSG_RENDER_TIMING=1`):** **`0` frames rendered** during the entire 45 s idle window (`p3_cpu/app_render_timing.log`).
- **Syscall wakeups (`p3_cpu/idle_wakeups.strace`, 16 s idle capture):** **`6` poll wakeups in 16 s = `0.38` wakeups/sec** (driven by Qt's internal 15 s `midnightTimer` / glib event loop); **`0` `getdents64`**, **`0` `execve`**, **`0` filesystem stats**.
- **Thread & FD expiry:** After Qt's 30 s `QThreadPool::expiryTimeout` (`thumbnail_provider.cpp:470`), threads dropped cleanly from **`15 → 4`** (`t = 38–49 s`) and open FDs dropped from **`31 → 14`**.
- **Conditional animation caveat (code inspection, `verified`):** `qml/components/UsageBar.qml:36-43` runs an infinite wavy `NumberAnimation` (`running: visible && !theme.lowPower`), which is active **only** while `PCView` ("This PC") or `PropertiesDialog` is visible — not in the normal file browsing view.

---

## 5. `inotify` Event Storm & Cache Self-Trigger Audit (Refutes Hypotheses 15 & 17)

Tested in `p3_cpu/inotify_burst.strace`: while viewing a watched directory, an external script created **500 files rapidly** in a tight loop while `strace` traced `inotify` reads and `getdents64` rescans:

- **Result (`verified`):** Loaf coalesced the 500 file-creation events into **`4` `getdents64` calls (~2 directory rescans total)** — no storm, no spin loop.
- **Thumbnail cache self-trigger check:** Writing hundreds of PNGs into `$XDG_CACHE_HOME/thumbnails/` triggered **`0` `inotify` watches or rescans** (the cache directory is never watched).
- **Verdict:** Both Hypothesis 15 (`inotify` storms) and Hypothesis 17 (unwired debounce) are **refuted** on HEAD.
