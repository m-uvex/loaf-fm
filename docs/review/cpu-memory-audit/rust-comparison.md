# Rust 0.5.1 vs C++26 0.6.0 Baseline Comparison

**Purpose:** Separate **port regressions** introduced by the C++26 / Qt 6.12 rewrite (`0.6.0`, commit `0d79591`) from **pre-existing behaviors** inherited from the Rust `0.5.1` binary (`/run/current-system/sw/bin/loaf` → `/nix/store/0mhpmrwrhrj2ia0xxkjbggs9yvi8ajiv-loaf-0.5.1/bin/loaf`).

Both binaries were tested back-to-back on the **exact same synthetic dataset** (`Pictures`, `Videos`, `Downloads`, `Documents/PDFs`, `Documents/hundred-k`, `Desktop`) with identical isolated `HOME`/`XDG_*`, cold thumbnail cache, headless `QT_QPA_PLATFORM=offscreen`, and the same scripted navigation workload (`p0_prod_baseline` vs `p4_rust_baseline`) plus isolated `strace` checks (`p1_recursion` vs `p4_rust_strace`).

---

## 1. Side-by-Side Resource Comparison (Identical 1-Cycle Media Workload)

| Metric | Rust `0.5.1` (`p4_rust_baseline`) | C++26 `0.6.0` (`p0_prod_baseline`) | Delta (C++26 vs Rust) | Verdict |
|---|---:|---:|---:|---|
| **Startup RSS** | `131.24 MB` (`46.64` anon, `84.60` file) | **`106.32 MB`** (`32.09` anon, `74.24` file) | **`-24.92 MB` (-19%)** | **Port improvement** |
| **Peak RSS** | `234.79 MB` (PSS `184.95 MB`) | **`220.28 MB`** (PSS `181.70 MB`) | `-14.51 MB` | Similar (C++ starts lower) |
| **Settled RSS** (after idle) | `232.85 MB` (`141.53` anon, `91.32` file) | `220.28 MB` (`140.02` anon, `80.25` file) | `-12.57 MB` | Similar |
| **RSS Growth (Start → Settled)** | **`+101.61 MB`** (`0.8%` returned) | **`+113.95 MB`** (`0.0%` returned) | `+12.34 MB` | **Pre-existing** (same glibc arena retention) |
| **`anon_mmap_arenas` settled (`smaps`)** | `91.75 MB` | `96.16 MB` | `+4.41 MB` | **Pre-existing** |
| **`glibc_main_heap` settled (`smaps`)** | `41.25 MB` | `35.40 MB` | `-5.85 MB` | Similar |
| **`fonts_fontconfig` settled (`smaps`)** | `21.62 MB` | `12.80 MB` | `-8.82 MB` | **Port improvement** |
| **Total Main-Process CPU** | **`18.07 s`** | **`24.10 s`** | **`+6.03 s` (+33.4%)** | **Port regression** (`CSizeLane` recursion) |
| **Peak CPU %** | **`86.0%`** | **`148.0%`** | **`+62.0 pts`** | **Port regression** |
| **Idle Avg CPU %** | `0.0%` | `0.0%` | `0.0%` | Tie (both clean at idle) |
| **Threads (max / end)** | `13 / 12` | `15 / 14` | `+2 / +2` | Slightly more pooled threads |
| **Open FDs (max / end)** | `27 / 20` | `31 / 24` | `+4 / +4` | Similar |
| **Max Concurrent Children** | `6` | **`2`** | **`-4`** | **Port improvement** |
| **Peak Child Tree RSS** | `49.43 MB` | `72.36 MB` | `+22.93 MB` | Both spawn `ffmpegthumbnailer` & `evince-thumbnailer` |
| **Background Helper Churn (`children_seen` samples)** | `gdbus`: **76**, `lsblk`: **3**, `gsettings`: **5**, `gio`: 1, `ffmpegthumbnailer`: 17, `evince-thumbnailer`: 12 | `ffmpegthumbnailer`: 15, `evince-thumbnailer`: 10 (**0** `gdbus`, **0** periodic `lsblk`/`gsettings`) | **Eliminated 85+ helper samples** | **Major port improvement** |

---

## 2. Recursion Syscall Comparison (`strace` on Identical Actions)

Reproduce: `python3 docs/review/cpu-memory-audit/harness/run_phase4_rust_strace.py`

| Action | Metric | Rust `0.5.1` (`p4_rust_strace`) | C++26 `0.6.0` (`p1_recursion`) | Verdict |
|---|---|---:|---:|---|
| **02: Single-click folder (`subtree_1k`)** | Dirs opened beyond displayed | **`0`** | **`11`** | **100% port regression** |
| | `getdents64` | **`0`** | **`22`** | |
| | `stat` beyond depth 1 | **`0`** | **`1,010`** | |
| | Max depth below displayed | **`0`** | **`3`** | |
| **04: Double-click open (`subtree_1k`)** | Dirs opened beyond displayed | **`0`** | **`10`** | **100% port regression** |
| | `getdents64` | **`2`** | **`26`** | |
| | `stat` beyond depth 1 | **`2`** | **`1,000`** | |
| **07: Open `Documents` (104k subtree)** | Dirs opened beyond displayed | **`0`** | **`2,019`** (mid-walk) | **100% port regression** |
| | `getdents64` | `128` | **`4,121`** | |
| | `stat` beyond depth 1 | **`2`** | **`9,807+`** | |
| | Max depth below displayed | `2` | **`14`** | |

*Note on Rust `07_open_documents_104k` (`execve=110`):* Rust `0.5.1` ran no recursive folder size walk (`dirs_beyond = 0`), while its background D-Bus/theme helpers and external thumbnailer probes still produced `execve` churn (`gdbus`/`gsettings`/`lsblk`) that C++26 eliminated.

---

## 3. Classification Verdict

1. **Port Regressions (new in C++26 `0.6.0`):**
   - **Unbounded recursive `CSizeLane` walks** on every single-click folder selection, double-click open, sidebar navigation, Back/Forward, and tab switch (`dirs_beyond = 10..2,019` vs Rust's `0`).
   - **+33% higher total CPU (`24.10 s` vs `18.07 s`) and +62 pts peak CPU (`148%` vs `86%`)** driven directly by `CSizeLane` plus higher concurrent worker utilization.
2. **Pre-existing Long-Standing Behaviors (present in BOTH Rust `0.5.1` and C++26 `0.6.0`):**
   - **~100–114 MB non-returning RSS growth after browsing media** (`Rust: +101.61 MB`, `anon_mmap_arenas = 91.75 MB`; `C++26: +113.95 MB`, `anon_mmap_arenas = 96.16 MB`) caused by glibc multi-arena retention and full-resolution Qt PNG decoding (`QPngHandler`).
   - **Per-file external thumbnailer spawning** (`ffmpegthumbnailer` for video, `evince-thumbnailer` for PDF) costing `139–264 ms` latency and `50–80 MB` child RSS per batch.
3. **Port Improvements (C++26 `0.6.0` better than Rust `0.5.1`):**
   - **`-24.92 MB` lower startup RSS** (`106.32 MB` vs `131.24 MB`).
   - **Eliminated persistent `gdbus` + repeated `lsblk`/`gsettings` subprocess churn** (replaced with native Qt D-Bus / `inotify` `/dev/disk/by-uuid` watching and one-time startup queries).
