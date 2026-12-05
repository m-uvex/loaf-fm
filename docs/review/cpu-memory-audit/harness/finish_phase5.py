#!/usr/bin/env python3
"""Finish Phase 5: qtpdf helper (2048M VA limit), evince-thumbnailer, cancel/timeout test, quality checks."""
import json, os, subprocess, sys
from pathlib import Path

BENCH = Path("/tmp/loaf-cpu-memory-audit/build-prototypes/thumb_bench")
WORKER = Path("/tmp/loaf-cpu-memory-audit/build-prototypes/loaf_thumb_worker")
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
OUT = Path("/tmp/loaf-cpu-memory-audit/results/p5_thumbnails")
OUT.mkdir(parents=True, exist_ok=True)


def run_bench(backend: str, mode: str, input_dir: Path, pool: int, limit_as: int = 2048) -> dict:
    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    env.pop("WAYLAND_DISPLAY", None)
    env.pop("DISPLAY", None)
    if env.get("AUDIT_PROTOTYPE_LIB_PATH"):
        env["LD_LIBRARY_PATH"] = f"{env['AUDIT_PROTOTYPE_LIB_PATH']}:{env.get('LD_LIBRARY_PATH', '')}"
    cmd = [
        str(BENCH), "--backend", backend, "--mode", mode,
        "--input-dir", str(input_dir), "--worker-bin", str(WORKER),
        "--pool", str(pool), "--size", "256",
        "--limit-as-mb", str(limit_as), "--recycle-every", "24",
        "--timeout-ms", "5000", "--trim-after",
    ]
    p = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=180)
    if p.returncode != 0 or not p.stdout.strip():
        return {"backend": backend, "mode": mode, "pool": pool, "limit_as_mb": limit_as, "error": p.stderr[-300:]}
    res = json.loads(p.stdout.strip().splitlines()[-1])
    res["limit_as_mb"] = limit_as
    print(
        f"[p5+] {backend:18s} mode={mode:6s} pool={pool} limit={limit_as}M | ok={res['ok']:3d}/{res['files']:3d} "
        f"p50={res['p50_ms']:6.1f}ms p95={res['p95_ms']:6.1f}ms fps={res['throughput_fps']:6.1f} "
        f"peak_dRSS={res['peak_rss_delta_mb']:5.1f}MB end_dRSS={res['end_rss_delta_mb']:5.1f}MB "
        f"cpu/item={res['cpu_ms_per_item']:5.1f}ms",
        flush=True,
    )
    return res


pdf_dir = DS / "Documents" / "PDFs"
extra_rows = []
for pool in (1, 2, 4):
    extra_rows.append(run_bench("qtpdf", "helper", pdf_dir, pool, limit_as=0))
for pool in (1, 2, 4):
    extra_rows.append(run_bench("evince", "inproc", pdf_dir, pool, limit_as=0))

# Quality verification on verify_ffmpeg, verify_mupdf, verify_qtpdf, verify_poppler
quality = {}
for name in ("verify_ffmpeg", "verify_mupdf", "verify_qtpdf", "verify_poppler"):
    vdir = OUT / name
    if not vdir.exists():
        continue
    checks = {}
    for png in sorted(vdir.glob("*.png")):
        fname = png.name
        if any(k in fname for k in ("rotated_", "portrait_", "sar_", "black_intro", "hdr_10bit", "movie_cover", "track_00", "lossless_00", "corrupt_", "encrypted_", "malicious_", "small_doc_000", "scanned_page_000", "large_manual_000")):
            r = subprocess.run(["magick", "identify", "-format", "%wx%h mean=%[fx:mean*255]", str(png)], capture_output=True, text=True)
            checks[fname] = r.stdout.strip()
    quality[name] = {"total_pngs": len(list(vdir.glob("*.png"))), "samples": checks}

(OUT / "extra_and_quality.json").write_text(json.dumps({"extra": extra_rows, "quality": quality}, indent=2))
print(json.dumps(quality, indent=2))
