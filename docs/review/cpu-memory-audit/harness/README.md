# Audit Reproduction Harness & Prototype Benchmarks

This directory contains every script, profiler, and C++26 thumbnail backend prototype used to produce the CPU & memory audit in `docs/review/cpu-memory-audit/`.

All commands run with isolated temporary `HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, and `XDG_CACHE_HOME` directories under `/tmp/loaf-cpu-memory-audit/` and **never touch real user directories or the user's thumbnail cache**.

---

## Contents

### Dataset & Workload Harness
- `generate_dataset.py` — Deterministically generates the synthetic media-heavy directory tree (`Pictures` 1,206 files, `Videos` 118 files, `Downloads` 248 files, `Documents` 104,151 files incl. 90 PDFs / `deep-tree` / `many-subfolders` / `symlink-loops` / `hundred-k`, `Desktop` 11,120 files incl. `subtree_1k` & `subtree_10k`).
- `sampler.py` — 1 Hz sampler recording `/proc/<pid>/status`, `/proc/<pid>/stat`, `/proc/<pid>/smaps_rollup`, per-thread `/proc/<pid>/task/*/stat`, FD counts, and full child-process tree RSS/names, plus point-in-time full `smaps` snapshots.
- `workload_driver.py` — Runs Loaf headlessly (`QT_QPA_PLATFORM=offscreen`) with an injected QML test driver traversing media directories, scrolling grid/list views, opening Quick Look / Properties / tabs, and settling idle.
- `analyze_metrics.py` — Summarizes `metrics.csv`, `smaps_*.txt`, and `strace` logs into JSON/Markdown metrics.

### Phase Runners & Profilers
- `run_phase1_recursion.py` & `recheck_phase1.py` — Isolated 17-action `strace` recursion verification (waits for `directory_size_state === "ready"` before `AUDIT_ACTION_START`).
- `run_phase2_ablations.py` — Runs the 22-entry memory ablation & 4-cycle soak matrix against the instrumented scratch build.
- `run_heaptrack.py` — Runs `heaptrack` over the browsing workload and exports `heaptrack_print` summary.
- `run_phase3_cpu.py`, `run_phase3_perf_and_wakeups.py`, `sigprof_sampler.cpp` — Per-thread CPU, 45 s idle repaint & wakeup trace, 500-file `inotify` burst trace, and unprivileged 100 Hz `SIGPROF` call-stack profiler (`LD_PRELOAD`).
- `run_phase4_rust_strace.py` — Identical `strace` recursion checks against Rust `0.5.1` (`/run/current-system/sw/bin/loaf`).
- `run_phase5_benchmarks.py` & `finish_phase5.py` — Drives `thumb_bench` across FFmpeg, `ffmpegthumbnailer`, Qt Multimedia, MuPDF, Qt PDF, Poppler Qt6, and `evince-thumbnailer` (in-process & recycled helper, pool 1/2/4) and verifies output PNG quality.

### Prototype Thumbnail Backends (`prototypes/`)
- `CMakeLists.txt` — Builds `thumb_bench` and `loaf_thumb_worker` against FFmpeg, MuPDF, Qt6Pdf, Qt6Multimedia, and Poppler-Qt6.
- `thumbnail_renderer.hpp` — `IThumbnailRenderer` interface following Loaf's C++26 code conventions.
- `ffmpeg_thumbnail_renderer.{hpp,cpp}` — RAII `libavformat`/`libavcodec`/`libavutil`/`libswscale` renderer with `AVIOInterruptCB`, rotation, SAR, black-frame skip, and `attached_pic` support.
- `pdf_thumbnail_renderers.{hpp,cpp}` — `CMupdfThumbnailRenderer`, `CQtPdfThumbnailRenderer`, and `CPopplerPdfThumbnailRenderer`.
- `qtmultimedia_thumbnail_renderer.{hpp,cpp}` & `external_thumbnail_renderer.{hpp,cpp}` — Comparison backends.
- `thumb_worker_main.cpp` & `thumb_bench_main.cpp` — Bounded recycled helper process (`RLIMIT_AS`, wall timeout, binary pipe protocol) and multithreaded benchmark harness.

---

## Quick Reproduction Commands (Inside `nix develop .#audit`)

```bash
# 1. Generate synthetic datasets under /tmp/loaf-cpu-memory-audit/datasets
python3 docs/review/cpu-memory-audit/harness/generate_dataset.py --out /tmp/loaf-cpu-memory-audit/datasets

# 2. Run Phase 0 baseline on unmodified production binary
python3 docs/review/cpu-memory-audit/harness/workload_driver.py \
  --bin ./build/production/loaf \
  --dataset /tmp/loaf-cpu-memory-audit/datasets \
  --out /tmp/loaf-cpu-memory-audit/results/p0_prod_baseline

# 3. Run Phase 1 clean recursion strace suite
python3 docs/review/cpu-memory-audit/harness/recheck_phase1.py

# 4. Run Phase 4 Rust 0.5.1 comparison
python3 docs/review/cpu-memory-audit/harness/workload_driver.py \
  --bin /run/current-system/sw/bin/loaf \
  --dataset /tmp/loaf-cpu-memory-audit/datasets \
  --out /tmp/loaf-cpu-memory-audit/results/p4_rust_baseline
python3 docs/review/cpu-memory-audit/harness/run_phase4_rust_strace.py

# 5. Build and benchmark Phase 5 thumbnail prototypes
cmake -S docs/review/cpu-memory-audit/harness/prototypes \
      -B /tmp/loaf-cpu-memory-audit/build-prototypes -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build /tmp/loaf-cpu-memory-audit/build-prototypes
python3 docs/review/cpu-memory-audit/harness/run_phase5_benchmarks.py
python3 docs/review/cpu-memory-audit/harness/finish_phase5.py
```
