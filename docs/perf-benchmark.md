# Loaf Performance Benchmarks

Cross-platform benchmark notes, methodology, and performance evaluations for Loaf across large directories (12,000+ files), comparing refactored builds against prior releases and GNOME Nautilus.

---

## Executive Summary

| Test Environment | Metric | Previous Loaf | Refactored Loaf | GNOME Nautilus | Delta (Loaf vs Nautilus) |
| --- | --- | --- | --- | --- | --- |
| **Arch Linux / Niri** *(i3-1115G4)* | Cold Start (Median) | 538 ms | **364 ms** | — | **~32% faster** vs old Loaf |
| **NixOS / Hyprland** *(i5-8265U)* | Cold Start (Median) | — | **1,147 ms** | 2,098 ms | **~1.83x faster** (45.3% reduction) |
| **In-Process Micro-ops** | 20k Refilter (×10) | 70 ms | **7 ms** | — | **~10x faster** |
| **In-Process Micro-ops** | 30k Natural Sort | 19 ms | **16 ms** | — | **~15% faster** |

---

## Standard Test Fixture

All tests share the identical non-tmpfs dataset located at `~/loaf-bench/big` (12,020 total entries):

* **4,000** valid 1×1 PNG files (`photo_NNNNN.png`) stressing natural sorting and thumbnail pipelines.
* **6,000** text files (`IMG_2026-01-NN_NNNN.jpg.txt`).
* **1,000** Cyrillic-named UTF-8 files.
* **1,000** digit-prefixed Markdown files (`-report-N.md`).
* **20** subdirectories.

---

## Benchmark Suite 1: NixOS 26.11 / Hyprland

* **Tester**: m-uvex
* **Date**: 2026-11-08
* **Focus**: Release Candidate (v0.3.0) vs. System Release (v0.2.0) vs. Nautilus 50.2.2

### Machine Specifications

| Component | Specification |
| --- | --- |
| **Hardware** | HP Laptop 15-da1xxx (`lt-hp15-nix`) |
| **OS / Kernel** | NixOS 26.11 (Zokor), Linux kernel 6.18.58 |
| **CPU** | Intel Core i5-8265U (4C/8T, 1.60 GHz base, boost to 3.90 GHz) |
| **Memory** | 24 GiB DDR4 (~11 GiB available during run) |
| **GPU** | Intel UHD Graphics 620 + NVIDIA GeForce MX150 (2 GiB VRAM) |
| **Graphics Stack** | Mesa 26.2.5, OpenGL 4.6 (Compatibility Profile) |
| **Storage** | Micron 2210 512GB PCIe 3.0 NVMe SSD (`/dev/nvme0n1p3`) |
| **Display Server** | Wayland, Hyprland 0.56.2 (1920×1080 @ 60 Hz) |

### Cold Start to Rendered Folder (`bench-open.sh`)

Measures elapsed time from execution with `--new-window` to Hyprland IPC reporting the window mapped and populated with the directory title:

| Target | Samples (ms) | Median | Fastest | Relative Performance |
| --- | --- | --- | --- | --- |
| **Loaf 0.3.0 (New)** | 1042, 1147, 1256, 1129, 1393 | **1,147 ms** | **1,042 ms** | **1.83x faster** vs Nautilus (+22% vs v0.2.0) |
| **Loaf 0.2.0 (Old)** | 1471, 1405, 2028, 1384, 1867 | **1,471 ms** | **1,384 ms** | **1.43x faster** vs Nautilus |
| **Nautilus 50.2.2** | 1956, 1886, 2482, 3679, 2098 | **2,098 ms** | **1,886 ms** | Baseline |

---

## Benchmark Suite 2: Arch Linux / Niri

* **Tester**: SpikyGames123
* **Date**: 2026-10-28
* **Focus**: Directory model refactor validation (`src/listing.rs`, `src/pane.rs`, `qml/FilePane.qml`)

### Machine Specifications

| Component | Specification |
| --- | --- |
| **OS / Kernel** | Arch Linux, Linux kernel 7.2.11-arch1-1 |
| **CPU** | Intel Core i3-1115G4 (2C/4T, 3.00 GHz), active scaling governor |
| **Memory** | 7.5 GiB DDR4 (~3.4 GiB available during run) |
| **GPU** | Intel UHD Graphics (Tiger Lake GT2), Mesa 26.2.5, OpenGL 4.6 |
| **Display Server** | Wayland, Niri compositor (1920×1080) |
| **Input Daemon** | `ydotoold` |

### Results

#### 1. Cold Start to Visible Folder (`bench-open.sh`)

* **Loaf (Refactored 0.2.0)**: 364 ms, 345 ms, 435 ms (**Median: 364 ms**)
* **Loaf (System 0.2.1)**: 563 ms, 538 ms, 497 ms (**Median: 538 ms**)
* **Delta**: ~32% reduction in cold startup time.

#### 2. In-Process Micro-Benchmarks

* **Refilter (20,000 entries × 10 passes)**: Decreased from 70 ms to **7 ms** (~10x faster). Uses pre-lowercased name caches and `Arc` refcounting instead of deep clones on keystrokes and file events.
* **Natural Sort (30,000 digit-heavy names)**: Decreased from 19 ms to **16 ms** (~15% faster) using allocation-free chunk parsing.

#### 3. Interaction Smoke Test (`bench-scroll.sh`)

* **Loaf**: 30 keypresses, 1,135 ms wall time, 32 ms CPU, RSS 189,452 → 192,776 kB.
* **Nautilus**: 10 keypresses, 377 ms wall time, 18 ms CPU, RSS 166,692 → 169,220 kB.

---

## Methodology & Verification

Benchmark automation scripts are maintained in `docs/bench/`:

1. **Cold Start Validation (`bench-open.sh`)**:
* Terminates active instances (`pkill -x loaf` / `nautilus -q`) to guarantee single-instance D-Bus handoffs do not skew timings.
* Spawns the process targeting `~/loaf-bench/big` with `--new-window`.
* Polls compositor IPC every 10 ms for window creation and matching folder title:
* **Hyprland**: `hyprctl clients -j | jq -e '.[] | select(.title | contains(...))'`
* **Niri**: `niri msg --json windows | jq -e '.[] | select(.title | contains(...))'`


* Records elapsed time, kills the process, and pauses for compositor teardown.


2. **Scroll & Interaction Test (`bench-scroll.sh`)**:
* Focuses the target window via compositor IPC (`hyprctl dispatch focuswindow` or `niri msg action focus-window`).
* Injects down-arrow events via `ydotool` at fixed intervals.
* Samples `/proc/$PID/stat` (`utime` + `stime`) and `/proc/$PID/status` (`VmRSS`) before and after interaction to isolate CPU utilization from input daemon wall latency.


3. **Renderer Parity**:
* Evaluated with `QSG_INFO=1` to confirm hardware-accelerated QRhi OpenGL context initialization (`vsync 16.67 ms`).
* Nautilus evaluated with `GSK_RENDERER=ngl`.



---

## Benchmark Suite 3: Release Codegen Profile

* **Environment**: Arch Linux, AMD Ryzen 7 5700X (16 logical CPUs), 32 GiB RAM, Hyprland 0.57.2.
* **Date**: 2026-12-01
* **Method**: Clean `cargo build --release` runs in separate target directories on the same `/tmp` filesystem; baseline used one codegen unit, candidate used eight. Both retained thin LTO. Runtime tests used the 12,020-entry fixture above.

| Metric | Baseline (1 unit) | Candidate (8 units) | Change |
| --- | ---: | ---: | ---: |
| Clean release build | 225.6 s | **190.9 s** | **15.4% faster** |
| Process start to mapped folder (median of 3) | 361.7 ms | 365.1 ms | +0.9% |
| 60 Down-key interaction CPU (median of 3) | 510 ms | 510 ms | No measured change |

The codegen setting improves clean release-build time on this machine. The small startup difference and identical interaction CPU are within measurement noise; these tests do not establish a general runtime speedup.

### Current-source follow-up

After moving Steam/Heroic index warming off the UI thread and avoiding full index clones for path lookups, a clean eight-unit release build completed in **183.9 s**. Large-folder startup measured **403.1, 341.0, and 355.4 ms** (median **355.4 ms**). The prior eight-unit median was 365.1 ms, but the wider spread means this small sample does not establish a reliable runtime improvement.

---

## Benchmark Suite 4: Startup QML Compilation

* **Date**: 2026-12-31
* **Focus**: Why prebuilt packages launch slower than local builds, and the `.qmlc` rewrites seen during QML load.

### Findings

**Ahead-of-time units are rejected unless the Qt version matches exactly.**
`cxx-qt-build` runs `qmlcachegen` at build time and links the compiled QML
units into the binary. At startup Qt only accepts a unit whose recorded Qt
version equals the running Qt *exactly* (`Unit::verifyHeader` in
`qtdeclarative`). A package binary built against one Qt and run against a
distro's Qt discards **all** of its units and falls back to compiling QML at
runtime. On a fresh cache that writes the whole corpus (119 `.qmlc` files in
the measurement below); every later launch still recompiles and rewrites 28
startup documents until the package is rebuilt against the running Qt. This
is the gap between the system install and the local build, and matches the
earlier observation of ~28 `.qmlc` rewrites per launch. The Arch package is
therefore now built inside an Arch container against Arch's own Qt; the
AppImage bundles its Qt and is unaffected.

### Measurements

* **Environment**: Arch Linux, Linux 7.3.11-arch1-2, Intel Core i3-1115G4 (4 threads), 7.4 GiB RAM, Niri (Wayland), Qt 6.12.1, `powersave` governor.
* **Fixture**: `~/loaf-bench/big` (12,020 entries).
* **Method**: 9 cold-start samples per configuration in rotating, interleaved order on an active desktop session. The installed package is `/usr/bin/loaf` (`loaf 0.6.0-1`, built before this change and against an older Qt); the local build is the release binary of this branch linking the system's Qt 6.12.1.

#### Cold start to rendered folder (`bench-open.sh`)

| Configuration | AOT QML units | Samples (ms) | Median |
| --- | --- | --- | ---: |
| Installed 0.6.0 package (pre-fix) | rejected (recompiled) | 1506–2613 | **1541 ms** |
| Local release build | accepted | 530–716 | **602 ms** |

The installed package launches about 2.6x slower than the local build.

#### QML disk cache (`XDG_CACHE_HOME` pointed at a fresh directory)

| Binary | First launch `.qmlc` files written | Second launch rewritten |
| --- | ---: | ---: |
| Installed 0.6.0 package | 119 | 28 |
| Local release build | 0 | 0 |

This reproduces the mismatch mechanism directly: the packaged binary compiles the QML corpus on the first launch and still rewrites 28 cache files on every subsequent launch, while the local build serves every document from its embedded AOT units.

#### JIT threshold experiment (not adopted)

Raising `QV4_JIT_CALL_THRESHOLD` from Qt's default 3 to 16 reduced executable-permission `mprotect` calls from 364 to 220 per run (~40%; total `mprotect` calls, including loader and library traffic, fell from 4574–4596 to 4290–4300), but did not measurably improve startup. Cold-start medians were 602 ms at threshold 3 and 586 ms at 16 (overlapping ranges 530–716 and 527–713), and a 9-sample CPU-time probe at window map gave 600 ms vs 660 ms. The change was dropped.

### Verifying

```bash
# Which path each QML document took (AOT unit / disk cache / fresh compile;
# "version mismatch" means the binary's units are stale for this Qt):
loaf -v 2>&1 | grep -i 'diskcache'

# Count QML cache files written in a throwaway cache directory:
XDG_CACHE_HOME=/tmp/loaf-cache loaf --new-window ~/loaf-bench/big
find /tmp/loaf-cache -name '*.qmlc' | wc -l

# Cold start after a Qt update vs a warm cache:
bash docs/bench/bench-open.sh $(which loaf) loaf ~/loaf-bench/big
```

---

## Reproducing Benchmarks

### 1. Build Fixture & Release Binary

```bash
# Generate the 12,020-file test directory
bash docs/bench/loaf-bench-fixture.sh

# Compile optimized release binary
cargo build --release

```

### 2. Run Direct Cold Start Tests

```bash
# Test local release build
bash docs/bench/bench-open.sh target/release/loaf loaf ~/loaf-bench/big

# Test system-installed Loaf
bash docs/bench/bench-open.sh $(which loaf) loaf ~/loaf-bench/big

# Test system GNOME Nautilus
bash docs/bench/bench-open.sh $(which nautilus) nautilus ~/loaf-bench/big

```

### 3. Automated Sampling with Hyperfine

```bash
hyperfine --warmup 2 --runs 10 \
  --export-markdown bench-summary.md \
  'bash docs/bench/bench-open.sh target/release/loaf loaf ~/loaf-bench/big' \
  'bash docs/bench/bench-open.sh $(which loaf) loaf ~/loaf-bench/big' \
  'bash docs/bench/bench-open.sh $(which nautilus) nautilus ~/loaf-bench/big'

```

### 4. Frame Pacing & VSync Audit

Inspect per-frame sync, render, and swap times against the 16.6 ms (60 Hz) window budget:

```bash
QSG_RENDER_TIMING=1 target/release/loaf --new-window ~/loaf-bench/big

```
