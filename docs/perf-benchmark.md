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
* **Focus**: Why prebuilt packages launch slower than local builds, and the wave of `mprotect` calls plus `.qmlc` rewrites seen during QML load.

### Findings

Two separate mechanisms tax every launch:

1. **Ahead-of-time units are rejected unless the Qt version matches exactly.**
   `cxx-qt-build` runs `qmlcachegen` at build time and links the compiled QML
   units into the binary. At startup Qt only accepts a unit whose recorded Qt
   version equals the running Qt *exactly* (`Unit::verifyHeader` in
   `qtdeclarative`). A package binary built against one Qt and run against a
   distro's Qt discards **all** of its units, parses and compiles every QML
   document from scratch, and writes the results to the on-disk qmlcache
   (`~/.cache/loaf/qmlcache/*.qmlc`). Each Qt update invalidates that cache
   again, so on rolling distros many launches pay the full compile plus a
   rewrite of every startup document. This is the gap between the system
   install (538 ms) and the local build (364 ms) in Suite 2, and why ~28
   `.qmlc` files were rewritten per launch. The Arch package is therefore now
   built inside an Arch container against Arch's own Qt; the AppImage bundles
   its Qt and is unaffected.

2. **QV4 JIT tier-up happens on every launch.** Qt compiles a JS function to
   machine code after it has been called three times (`QV4_JIT_CALL_THRESHOLD`
   default). Startup evaluates hundreds of small bindings a few times each, so
   every launch spends a burst of JIT compilations — the ~1,200 `mprotect`
   calls observed under `strace` — for code that never becomes hot. Loaf now
   raises the threshold to 16 by default, keeping one-shot startup code
   interpreted (cheap for the few times it runs) while delegate bindings,
   filters, and animation code still tier up after a few more calls. Override
   with `QV4_JIT_CALL_THRESHOLD` in the environment.


### Measurements

* **Environment**: Arch Linux, Linux 7.3.11-arch1-2, Intel Core i3-1115G4 (4 threads), 7.4 GiB RAM, Niri (Wayland), Qt 6.12.1, `powersave` governor.
* **Fixture**: `~/loaf-bench/big` (12,020 entries).
* **Method**: 9 cold-start samples per configuration in rotating, interleaved order on an active desktop session. The installed package is `/usr/bin/loaf` (`loaf 0.6.0-1`, built before this change and against an older Qt); the local build is the release binary of this branch linking the system's Qt 6.12.1.

#### Cold start to rendered folder (`bench-open.sh`)

| Configuration | AOT QML units | `QV4_JIT_CALL_THRESHOLD` | Samples (ms) | Median |
| --- | --- | ---: | --- | ---: |
| Installed 0.6.0 package (pre-fix) | rejected (recompiled) | 3 (Qt default) | 1506–2613 | **1541 ms** |
| Local release build | accepted | 3 | 530–716 | **602 ms** |
| Local release build | accepted | 16 (new default) | 527–713 | **586 ms** |

The installed package launches about 2.6x slower than the local build. Between the local build at threshold 3 and the new default of 16 the median difference is only 16 ms (2.7%), well inside the sample ranges; a separate 9-sample CPU-time probe (`/proc/<pid>/stat` at window map) was similarly inconclusive (median 600 ms at threshold 3 vs 660 ms at 16). The threshold change does not produce a reliable whole-startup speedup at this sample size.

#### JIT memory-protection activity (`strace -f -e trace=mprotect`, fixed 4 s startup window)

| `QV4_JIT_CALL_THRESHOLD` | `mprotect` calls (3 runs) | `PROT_EXEC` calls per run |
| ---: | --- | ---: |
| 3 (old default) | 4574, 4574, 4596 | 364 |
| 16 (new default) | 4297, 4300, 4290 | 220 |

Raising the threshold removes 144 executable-permission `mprotect` transitions (~40%); total `mprotect` calls, including loader and library traffic, drop by ~280 (~6%). Leaving the variable unset produced the same counts as threshold 16 (4295 total, 220 `PROT_EXEC`), confirming the new default is applied. Absolute totals include every traced thread and loader/library protection changes, so they differ from the earlier ~1,200 observation; only the delta between thresholds on the same binary and Qt is comparable.

#### QML disk cache (`XDG_CACHE_HOME` pointed at a fresh directory)

| Binary | First launch `.qmlc` files written | Second launch rewritten |
| --- | ---: | ---: |
| Installed 0.6.0 package | 119 | 28 |
| Local release build | 0 | 0 |

This reproduces the mismatch mechanism directly: the packaged binary compiles the QML corpus on the first launch and still rewrites 28 cache files on every subsequent launch, while the local build serves every document from its embedded AOT units. The 28 rewritten files match the earlier observation.

### Verifying

```bash
# Which path each QML document took (AOT unit / disk cache / fresh compile;
# "version mismatch" means the binary's units are stale for this Qt):
loaf -v 2>&1 | grep -i 'diskcache'

# JIT work at startup, before and after the threshold change:
strace -c -f -e trace=mprotect loaf --new-window /tmp 2>&1 | tail -5
QV4_JIT_CALL_THRESHOLD=3 loaf --new-window /tmp   # old behavior for A/B runs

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
