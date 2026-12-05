# Thumbnail Backends Evaluation, Benchmarks & Architecture Proposal

**Status:** Audit & prototype benchmark only — **not applied** to the main tree. Prototype code lives in [harness/prototypes/](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/harness/prototypes/).

---

## 1. Current State Verified via `execve`

Before proposing replacements, Phase 1 `strace` (`16_open_videos_with_thumbnailers`, `17_open_pdfs_with_thumbnailers`) and Phase 2 `00_baseline` verified which external thumbnailers Loaf actually invokes today:

- **Videos (`mp4`, `mkv`, `webm`):** invokes `/nix/store/...-ffmpegthumbnailer-2.4.2/bin/ffmpegthumbnailer -i <in> -o <out> -s <size> -f` via freedesktop `.thumbnailer` discovery (`cpp/src/desktop/thumbnail_provider.cpp:346-386`).
  - Measured in `00_baseline`: `p50 = 139.0 ms` (`mp4`), `162.4 ms` (`mkv`), `145.0 ms` (`webm`); `p95 = 171.8–177.8 ms`; `72.4–82.9 MB` peak child RSS.
- **PDFs (`application/pdf`):** invokes `/nix/store/...-evince-48.4/bin/evince-thumbnailer -s <size> file://<in> <out>`.
  - Measured in `00_baseline`: `p50 = 264.3 ms`, `p95 = 291.1 ms`; even encrypted/corrupt PDFs spawn `evince-thumbnailer` and burn `185–207 ms` before failing.
- **WebP images (`image/webp`):** `0` thumbnailers invoked; all `189` WebP images failed in `8.7 ms` each because `qt6.qtimageformats` is missing from `qtEnv` in `nix/default.nix:21-27`!

---

## 2. Video Thumbnail Benchmark (`118` Files: H.264/HEVC/VP9/AV1, Rotated, Portrait, SAR, Black-Intro, 10-bit HDR, MP3/FLAC/MP4 `attached_pic`, 3 Corrupt; `size = 256`)

All prototypes implement `IThumbnailRenderer`, use RAII wrappers for C APIs, enforce `probesize = 2 MiB`, `analyzeduration = 2 s`, `thread_count = 1`, `AVIOInterruptCB` timeout/cancellation, display-matrix rotation, SAR aspect correction, black-frame skipping, and `AV_DISPOSITION_ATTACHED_PIC` extraction.

| Backend | Mode | Pool | OK / Total | p50 (ms) | p95 (ms) | Throughput (fps) | Host Peak ΔRSS (MB) | Host Settled ΔRSS (MB) | Total CPU / item (ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **`ffmpeg` (libav* direct)** | **in-process** | 1 | `115 / 118` | `17.5` | `28.1` | `55.8` | `+24.9` | `+16.7` | `12.1` |
| **`ffmpeg` (libav* direct)** | **in-process** | **2** | **`115 / 118`** | **`12.8`** | **`25.7`** | **`90.1`** | `+30.2` | `+20.4` | **`18.5`** |
| **`ffmpeg` (libav* direct)** | **in-process** | 4 | `115 / 118` | `15.2` | `26.7` | `253.7` | `+43.3` | `+21.9` | `12.1` |
| **`ffmpeg` (libav* direct)** | **recycled helper (`RLIMIT_AS=512M`, recycle=24)** | 1 | `115 / 118` | `18.3` | `335.4` | `14.4` | **`+1.0`** | **`+0.4`** | `24.9` |
| **`ffmpeg` (libav* direct)** | **recycled helper (`RLIMIT_AS=512M`, recycle=24)** | **2** | **`115 / 118`** | **`11.3`** | `162.7` | **`51.5`** | **`+1.5`** | **`+1.5`** | `20.2` |
| **`ffmpeg` (libav* direct)** | **recycled helper (`RLIMIT_AS=512M`, recycle=24)** | 4 | `115 / 118` | `15.2` | `677.7` | `49.0` | **`+2.7`** | **`+2.6`** | `26.5` |
| `ffmpegthumbnailer` (current) | external spawn/file | 1 | `115 / 118` | `404.5` | `920.6` | `2.1` | `+0.9`* | `+0.6`* | `135.0` |
| `ffmpegthumbnailer` (current) | external spawn/file | **2** | `115 / 118` | `229.6` | `268.2` | `8.5` | `+1.4`* | `+1.4`* | `101.7` |
| `ffmpegthumbnailer` (current) | external spawn/file | 4 | `115 / 118` | `400.3` | `442.2` | `9.9` | `+2.1`* | `+2.1`* | `112.7` |
| `qtmultimedia` (15-clip subset) | in-process | 1 | `0 / 15` | — | — | `0.2` | `+0.5` | `+0.5` | — |

\* External `ffmpegthumbnailer` hides `~40–80 MB` child RSS outside the host process.

### Video Quality & Edge-Case Verification (`extra_and_quality.json`)
All `115 / 115` valid files decoded accurately and all `3 / 3` corrupt files failed cleanly:
- **Display-matrix rotation (`90°`, `270°`):** `144×256` (`mean = 158.3`) — correctly rotated; `180°`: `256×144`.
- **Portrait (`1080×1920`):** `144×256` (`mean = 158.4`).
- **Anamorphic SAR (`4:3`):** `256×128` (`mean = 158.3`) — aspect corrected.
- **Black-intro (`2.5 s` black fade-in):** `256×144` (`mean = 63.75`) — skipped dark frames cleanly.
- **10-bit HDR (`yuv420p10le` MKV):** `256×144` (`mean = 158.38`) — clean `swscale` conversion.
- **Embedded cover art (`AV_DISPOSITION_ATTACHED_PIC`):** `track_00.mp3`, `lossless_00.flac`, `movie_cover_0.mp4` all produced crisp `256×256` cover thumbnails (`mean = 126.37`) without invoking a video decoder.
- **Qt Multimedia verdict:** Unsuitable — failed `0 / 15` headless offscreen, requires active media/event-loop plumbing, and pulls heavy multimedia plugin dependencies.

### Video Recommendation
- **Use FFmpeg C libraries (`libavformat`, `libavcodec`, `libavutil`, `libswscale`) directly** (Decision 1 confirmed with overwhelming numbers): at pool=2, **10.6× faster throughput** (`90.1` vs `8.5 fps` in-process; **6.1×** even via recycled helper at `51.5 fps`), **18–20× lower p50 latency** (`11.3–12.8 ms` vs `229.6 ms`), and **5.0–5.5× lower CPU/item**.
- **Dynamic linking required:** Link system FFmpeg shared libraries dynamically (`35 MiB` store dir: `libavcodec` `21 MiB`, `libavformat` `3.4 MiB`, `libswscale` `2.0 MiB`, `libavutil` `1.3 MiB`). See [license-compliance.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/license-compliance.md) regarding NixOS's GPL-3.0 FFmpeg build flags.

---

## 3. PDF Thumbnail Benchmark (`90` Files: 45 Small, 15×60p Manuals, 20 Scanned 300-DPI, 5 AES-256 Encrypted, 5 Corrupt/Malicious; `size = 256`)

| Backend | License | Mode | Pool | OK / Total | p50 (ms) | p95 (ms) | Throughput (fps) | Host Peak ΔRSS (MB) | Host Settled ΔRSS (MB) | Total CPU / item (ms) | Store / Lib Footprint |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **in-process** | 1 | `82 / 90` | `4.0` | **`9.2`** | `157.2` | `+6.3` | `+5.3` | **`5.4`** | `52 MiB` (`libmupdf.so`) |
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **in-process** | **2** | **`82 / 90`** | `9.1` | **`11.0`** | **`167.9`** | `+8.2` | `+5.4` | **`9.9`** | `52 MiB` |
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **in-process** | 4 | `82 / 90` | `24.3` | **`29.9`** | **`177.9`** | `+11.5` | `+6.2` | `13.3` | `52 MiB` |
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **recycled helper (`RLIMIT_AS=512M`)** | 1 | `82 / 90` | `4.5` | **`8.3`** | `58.2` | **`+0.9`** | **`+0.4`** | `10.1` | `52 MiB` |
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **recycled helper (`RLIMIT_AS=512M`)** | **2** | **`82 / 90`** | **`5.6`** | **`11.2`** | **`88.8`** | **`+1.6`** | **`+1.6`** | **`11.9`** | `52 MiB` |
| **`mupdf` (`1.28.5`)** | **AGPL-3.0+** | **recycled helper (`RLIMIT_AS=512M`)** | 4 | `82 / 90` | `8.0` | **`15.8`** | `99.0` | **`+2.5`** | **`+2.3`** | `17.0` | `52 MiB` |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **in-process** | 1 | `80 / 90` | **`2.8`** | `56.3` | `66.8` | `+5.0` | `+4.7` | `14.3` | `422 MiB` Nix output (`libQt6Pdf.so` `31 MiB`, `libQt6WebEngineCore.so` `296 MiB`) |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **in-process** | **2** | `80 / 90` | **`4.1`** | `111.3` | `64.3` | `+11.6` | `+5.4` | `18.2` | `422 MiB` Nix output |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **in-process** | 4 | `80 / 90` | `11.0` | `226.6` | `70.7` | `+5.7` | `+4.3` | `14.2` | `422 MiB` Nix output |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **helper (`RLIMIT_AS=512M/2048M`)** | 1–2 | **`0 / 90` (CRASH)** | — | — | — | — | — | — | **`SIGTRAP` (`rc=-5`): Chromium PartitionAlloc VA cage** |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **helper (`RLIMIT_AS=0`, needs cgroup v2)** | 1 | `80 / 90` | `3.8` | `63.0` | `35.9` | `+0.8` | `+0.4` | `20.3` | `422 MiB` Nix output |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **helper (`RLIMIT_AS=0`, needs cgroup v2)** | **2** | `80 / 90` | `5.0` | `75.7` | `56.5` | `+1.2` | `+1.4` | `23.7` | `422 MiB` Nix output |
| **`qtpdf` (`QPdfDocument`)** | **LGPL-3** | **helper (`RLIMIT_AS=0`, needs cgroup v2)** | 4 | `80 / 90` | `6.6` | `134.0` | `62.3` | `+2.3` | `+2.3` | `36.5` | `422 MiB` Nix output |
| `poppler-qt6` (`26.11.0`, comparison) | GPL-2+/3+ | in-process | 1 | `81 / 90` | `6.9` | `42.5` | `60.6` | `+9.5` | `+8.6` | `15.0` | `6.8 MiB` (`libpoppler` `5.1 MiB` + `qt6` `857 KiB`) |
| `poppler-qt6` (`26.11.0`, comparison) | GPL-2+/3+ | in-process | **2** | `81 / 90` | `9.4` | `43.4` | `95.4` | `+11.3` | `+9.2` | `17.3` | `6.8 MiB` |
| `poppler-qt6` (`26.11.0`, comparison) | GPL-2+/3+ | in-process | 4 | `81 / 90` | `6.4` | `68.6` | `162.4` | `+12.3` | `+9.9` | `20.2` | `6.8 MiB` |
| `evince-thumbnailer` (current) | GPL-2+ | external spawn/file | 1 | `81 / 90` | `239.3` | `276.1` | `4.2` | `+0.9`* | `+0.6`* | `110.2` | `19 MiB` (+ GNOME/poppler closure) |
| `evince-thumbnailer` (current) | GPL-2+ | external spawn/file | **2** | `81 / 90` | `326.6` | `352.4` | `6.4` | `+1.3`* | `+1.2`* | `130.3` | `19 MiB` |
| `evince-thumbnailer` (current) | GPL-2+ | external spawn/file | 4 | `81 / 90` | `601.1` | `633.5` | `7.0` | `+1.9`* | `+1.9`* | `168.8` | `19 MiB` |

### Critical Technical Findings on the PDF Candidates
1. **PDFium global lock inside `QPdfDocument` (`verified`):** In-process `qtpdf` throughput barely moves from pool 1 (`66.8 fps`) to pool 2 (`64.3 fps`) to pool 4 (`70.7 fps`), while p95 latency **quadruples** (`56.3 → 111.3 → 226.6 ms`) because PDFium serializes rendering behind a global mutex. Running `qtpdf` in 2 separate helper processes actually *improved* p95 (`111.3 → 75.7 ms`) by bypassing the global mutex!
2. **`qtpdf` + `RLIMIT_AS` incompatibility (`verified`):** Chromium's PartitionAlloc inside `libQt6Pdf.so` reserves a large virtual address cage at startup and terminates immediately with `SIGTRAP` (`rc = -5`) whenever `RLIMIT_AS <= 2048 MiB`. Any isolated helper using Qt PDF must use **cgroup v2 `memory.max`** (e.g., via `systemd-run --user --scope -p MemoryMax=512M`) instead of `setrlimit(RLIMIT_AS)`.
3. **MuPDF + GCC 16 C++26 quirk (`verified`):** `mupdf/fitz.h` includes `<stdckdint.h>` inside `extern "C"`, which fails under GCC 16 C++26 (`error: template with C linkage`). Workaround is trivial: `#include <stdckdint.h>` at file scope *before* `#include <mupdf/fitz.h>`.
4. **Error/malicious PDF handling:**
   - `qtpdf` strictly rejected all 5 encrypted + all 5 corrupt/malicious files (`80 / 90`).
   - `mupdf` (`82 / 90`) and `poppler` (`81 / 90`) repaired `malicious_huge_box.pdf` (and `mupdf` repaired `corrupt_truncated.pdf`) into bounded `256×256` white thumbnails without OOM or hang because our renderer clamps target scale to `size` (`256 px`) and caps the MuPDF store at `32 MiB`.
5. **Nix closure weight:** `qt6.qtwebengine` is a single `422 MiB` Nix output bundling `libQt6WebEngineCore.so` (`296 MiB`) alongside `libQt6Pdf.so` (`31 MiB`). Unless Nixpkgs splits `qtpdf` into a separate output, depending on `qt6.qtwebengine` adds ~`422 MiB` to Loaf's Nix package closure (vs `52 MiB` for `mupdf`).

### Quantified "Materially Better" Verdict (Decision 2 & Decision 5 — User Input Needed)

| Criterion | Winner | Margin (at default pool = 2) |
|---|---|---|
| Throughput (mixed + scanned PDFs) | **MuPDF** | **2.6× faster in-process** (`167.9` vs `64.3 fps`); **1.6× faster in helper** (`88.8` vs `56.5 fps`) |
| Tail latency (p95, scanned 300-DPI PDFs) | **MuPDF** | **10.1× lower in-process** (`11.0` vs `111.3 ms`); **6.8× lower in helper** (`11.2` vs `75.7 ms`) |
| Median latency (p50, simple text PDFs) | **Qt PDF** | **2.2× lower in-process** (`4.1` vs `9.1 ms`); tie in helper (`5.0` vs `5.6 ms`) |
| CPU cost per PDF | **MuPDF** | **1.8–2.6× lower** (`5.4–9.9 ms` vs `14.3–18.2 ms`) |
| Settled RSS delta | **Tie** | `+5.4 MB` vs `+5.4 MB` in-process; `+1.6` vs `+1.4 MB` in helper |
| Nix package closure size | **MuPDF** | **8× smaller** (`52 MiB` vs `422 MiB` `qtwebengine`) |
| Helper `RLIMIT_AS` compatibility | **MuPDF** | Works at `512 MiB` (`qtpdf` requires cgroup v2) |
| **Licensing impact** | **Qt PDF** | **No license change** (LGPL-3 dynamic, keeps Loaf MIT) vs **AGPL-3.0-or-later binary** for MuPDF |

**Recommendation for the user decision (Decision 5):**
- **Choose MuPDF (in-process Option A or recycled helper)** if you browse scan-heavy PDF folders regularly, want `8×` smaller Nix closure (`52 MiB` vs `422 MiB`), and accept AGPL-3.0-or-later distributed binaries (see [license-compliance.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/license-compliance.md)).
- **Choose Qt PDF (`QPdfDocument`)** if avoiding AGPL-3.0-or-later on binaries (and upstream `m-uvex/loaf-fm` MIT compatibility) outweighs the 2.6× throughput / 10× scanned-PDF p95 gap — Qt PDF is **already 10× faster than `evince-thumbnailer`** (`64.3` vs `6.4 fps`) and has faster p50 on regular text PDFs (`2.8–4.1 ms`).

---

## 4. Isolation Trade-Off: In-Process vs Bounded Recycled Helper Process (Decision 4)

We benchmarked `loaf_thumb_worker`: a small companion executable speaking length-prefixed binary frames over `stdin`/`stdout` pipes (`QProcess`), enforcing `RLIMIT_AS = 512 MiB`, per-request wall timeout (`10 s`), and automatic worker recycling every `24` completed jobs (so any decoder fragmentation, leak, or glibc arena retention is 100% returned to the OS on exit).

| Metric (pool = 2) | FFmpeg In-Process | FFmpeg Recycled Helper | MuPDF In-Process | MuPDF Recycled Helper |
|---|---:|---:|---:|---:|
| Throughput (fps) | **`90.1`** | `51.5` (`-43%`, still **6.1×** faster than `ffmpegthumbnailer`) | **`167.9`** | `88.8` (`-47%`, still **13.9×** faster than `evince`) |
| Latency p50 / p95 (ms) | `12.8 / 25.7` | `11.3 / 162.7` (recycle spikes p95) | `9.1 / 11.0` | `5.6 / 11.2` |
| **Host RSS Peak / Settled Δ** | `+30.2 / +20.4 MB` | **`+1.5 / +1.5 MB`** (**-93%!**) | `+8.2 / +5.4 MB` | **`+1.6 / +1.6 MB`** (**-70%!**) |
| Crash containment (corrupt/malicious media) | Crashes entire Loaf UI | **Kills worker only; Loaf marks fail & respawns** | Crashes entire Loaf UI | **Kills worker only; Loaf marks fail & respawns** |
| Hard memory ceiling & hang kill | Soft (`AVIOInterruptCB`) | **Hard `RLIMIT_AS` + `SIGKILL` on timeout** | Soft (`32 MiB` store) | **Hard `RLIMIT_AS` + `SIGKILL` on timeout** |
| Licensing (if linking MuPDF) | AGPL-3.0+ | **Still AGPL-3.0+** (not for license isolation) | AGPL-3.0+ | **Still AGPL-3.0+** |

**Recommendation:** **Use a bounded recycled helper (`loaf_thumb_worker`, pool = 2, recycle every 32–64 jobs, `RLIMIT_AS = 512 MiB` for FFmpeg/MuPDF or cgroup v2 for Qt PDF)** for **video and PDF** (plus optionally >4 MP non-downscaling PNGs/WebPs). It keeps Loaf's main process RSS growth near `+1.5 MB` for media decoding, guarantees corrupt videos/PDFs can never crash the file manager, returns 100% of libavcodec/PDF decoder memory to the OS, and is still **6×–14× faster** than today's per-file external thumbnailers. (If maximum raw throughput and simplest packaging are preferred over crash isolation, in-process + `mallopt(M_MMAP_THRESHOLD, 131072)` is the clean alternative.)

---

## 5. Fallback Policy & Clean C++26 Integration Sketch

### Dispatch & Fallback Order
1. **Freedesktop disk cache check** (`normal`/`large`/`x-large` + `Thumb::MTime` + `fail/loaf-1.0`).
2. **Built-in image decode (`QImageReader`):** JPEG/WebP/SVG/etc. with `setScaledSize()` first, **without** calling `QMimeDatabase` first. For formats whose `QImageIOHandler` lacks `ScaledSize` (PNG) and whose header dimensions exceed `4 MP`, decode via streaming row-skip or helper process instead of full RGBA in-process.
3. **Built-in video / audio cover (`CFfmpegThumbnailRenderer` or `CThumbnailWorkerClient`):** handles `video/*` and `audio/*` (`attached_pic`).
4. **Built-in PDF (`CMupdfThumbnailRenderer` or `CQtPdfThumbnailRenderer`, depending on Decision 5):** handles `application/pdf`.
5. **Freedesktop `.thumbnailer` fallback (kept ONLY for unknown MIME types, e.g., `.kra`, `.xcf`, `.epub`, `.blend`):** removes `ffmpegthumbnailer` and `evince-thumbnailer` from the hot path while preserving desktop extensibility.

### Proposed C++26 Interface Sketch (Conforming to Code Style Rules)
```cpp
#pragma once

#include "qimage.h"
#include "qstring.h"

#include <atomic>
#include <chrono>

namespace loaf {

    enum class EThumbnailRenderStatus {
        Ok,
        Unsupported,
        Failed,
        Cancelled,
        TransientError
    };

    struct SThumbnailRenderResult {
        EThumbnailRenderStatus mStatus = EThumbnailRenderStatus::Unsupported;
        QImage                 mImage;
    };

    class IThumbnailRenderer {
    public:
        virtual ~IThumbnailRenderer() = default;

        [[nodiscard]] virtual bool supportsMime(const QString& mimeType) const = 0;

        [[nodiscard]] virtual SThumbnailRenderResult render(const QString&           filePath,
                                                            int                      targetSize,
                                                            std::chrono::milliseconds timeout,
                                                            const std::atomic<bool>& cancelled) const = 0;
    };

} // namespace loaf
```

Concrete implementations (all verified in [harness/prototypes/](file:///home/myamusashi/Projects/loaf-fm/docs/review/cpu-memory-audit/harness/prototypes/)):
- `CFfmpegThumbnailRenderer` — RAII wrappers (`CAvFormatContext`, `CAvCodecContext`, `CAvFrame`, `CAvPacket`, `CSwsContext`), `av_log_set_level(AV_LOG_QUIET)`, `AVIOInterruptCB` bound to `cancelled` + monotonic deadline, `probesize = 2 MiB`, `analyzeduration = 2 s`, `thread_count = 1`.
- `CMupdfThumbnailRenderer` or `CQtPdfThumbnailRenderer` — RAII `CMupdfContext`/`CMupdfDocument`/`CMupdfPixmap` (with `32 MiB` store cap, `#include <stdckdint.h>` before `<mupdf/fitz.h>`) or `QPdfDocument` wrapper.
- `CThumbnailWorkerClient` — manages up to 2 persistent `loaf_thumb_worker` processes with `RLIMIT_AS`, wall-clock watchdog, cancellation `SIGKILL` on hang, and automatic recycle after `N` jobs.
