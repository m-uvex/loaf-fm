#!/usr/bin/env python3
"""Phase 5: Benchmark Video (FFmpeg vs ffmpegthumbnailer vs QtMultimedia) and
PDF (MuPDF vs QtPdf vs Poppler-Qt6 vs evince-thumbnailer), in-process vs bounded helper.
"""
import json, os, subprocess, sys
from pathlib import Path

BENCH = Path("/tmp/loaf-cpu-memory-audit/build-prototypes/thumb_bench")
WORKER = Path("/tmp/loaf-cpu-memory-audit/build-prototypes/loaf_thumb_worker")
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
OUT = Path("/tmp/loaf-cpu-memory-audit/results/p5_thumbnails")
OUT.mkdir(parents=True, exist_ok=True)


def run_bench(backend: str, mode: str, input_dir: Path, pool: int, extra: list[str] | None = None) -> dict:
    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env.pop("WAYLAND_DISPLAY", None)
    env.pop("DISPLAY", None)
    if env.get("AUDIT_PROTOTYPE_LIB_PATH"):
        env["LD_LIBRARY_PATH"] = f"{env['AUDIT_PROTOTYPE_LIB_PATH']}:{env.get('LD_LIBRARY_PATH', '')}"
    cmd = [
        str(BENCH),
        "--backend", backend,
        "--mode", mode,
        "--input-dir", str(input_dir),
        "--worker-bin", str(WORKER),
        "--pool", str(pool),
        "--size", "256",
        "--limit-as-mb", "512",
        "--recycle-every", "24",
        "--timeout-ms", "5000",
        "--trim-after",
    ]
    if extra:
        cmd.extend(extra)
    p = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=180)
    if p.returncode != 0 or not p.stdout.strip():
        return {"backend": backend, "mode": mode, "pool": pool, "error": f"rc={p.returncode}: {p.stderr[-300:]}"}
    res = json.loads(p.stdout.strip().splitlines()[-1])
    print(
        f"[p5] {backend:18s} mode={mode:6s} pool={pool} | ok={res['ok']:3d}/{res['files']:3d} "
        f"p50={res['p50_ms']:6.1f}ms p95={res['p95_ms']:6.1f}ms fps={res['throughput_fps']:6.1f} "
        f"peak_dRSS={res['peak_rss_delta_mb']:5.1f}MB end_dRSS={res['end_rss_delta_mb']:5.1f}MB "
        f"cpu/item={res['cpu_ms_per_item']:5.1f}ms",
        flush=True,
    )
    return res


results = {"video": [], "pdf": []}

# Video benchmarks on Datasets/Videos (includes H264, HEVC, VP9, AV1, rotated, SAR, black-intro, 10bit HDR, large, cover-art audio, corrupt)
vid_dir = DS / "Videos"
for pool in (1, 2, 4):
    extra = ["--verify-dir", str(OUT / "verify_ffmpeg")] if pool == 2 else None
    results["video"].append(run_bench("ffmpeg", "inproc", vid_dir, pool, extra))
    results["video"].append(run_bench("ffmpeg", "helper", vid_dir, pool))
    results["video"].append(run_bench("ffmpegthumbnailer", "inproc", vid_dir, pool))

# Qt Multimedia comparison (single-threaded QEventLoop; small subset dir of 15 clips to keep time bounded)
qtmm_dir = OUT / "qtmm_subset"
qtmm_dir.mkdir(exist_ok=True)
for f in sorted(vid_dir.glob("*.mp4"))[:10] + sorted(vid_dir.glob("*.mkv"))[:3] + sorted(vid_dir.glob("corrupt_*"))[:2]:
    dst = qtmm_dir / f.name
    if not dst.exists():
        os.symlink(f, dst)
results["video"].append(run_bench("qtmultimedia", "inproc", qtmm_dir, 1))

# PDF benchmarks on Datasets/Documents/PDFs (small, 60p large, scanned 300dpi, AES-256 encrypted, corrupt/malicious)
pdf_dir = DS / "Documents" / "PDFs"
for backend in ("mupdf", "qtpdf", "poppler"):
    for pool in (1, 2, 4):
        extra = ["--verify-dir", str(OUT / f"verify_{backend}")] if pool == 2 else None
        results["pdf"].append(run_bench(backend, "inproc", pdf_dir, pool, extra))
for backend in ("mupdf", "qtpdf"):
    for pool in (1, 2, 4):
        results["pdf"].append(run_bench(backend, "helper", pdf_dir, pool))
for pool in (1, 2, 4):
    results["pdf"].append(run_bench("evince", "inproc", pdf_dir, pool))

(OUT / "benchmarks.json").write_text(json.dumps(results, indent=2))
print(f"[p5] Saved {OUT / 'benchmarks.json'}", flush=True)
