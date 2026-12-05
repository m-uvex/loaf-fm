#!/usr/bin/env python3
"""Phase 2: Automated ablation matrix & multi-cycle leak soak for Loaf-FM."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from analyze_metrics import summarize_metrics, summarize_smaps


def run_case(
    name: str,
    binary: Path,
    dataset: Path,
    out_root: Path,
    extra_env: dict[str, str],
    extra_args: list[str] | None = None,
    cycles: int = 1,
    idle_s: int = 15,
) -> dict:
    case_dir = out_root / name
    case_dir.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.update(extra_env)
    env["LOAF_AUDIT_MALLOC_LOG"] = str(case_dir / "mallinfo.jsonl")
    env["LOAF_AUDIT_MALLOC_XML"] = str(case_dir / "malloc_info.xml")
    if name in ("00_baseline", "06_decode_strict_cap"):
        env["LOAF_AUDIT_THUMB_STATS"] = str(case_dir / "thumb_stats.csv")

    cmd = [
        sys.executable,
        str(Path(__file__).parent / "workload_driver.py"),
        "--binary", str(binary),
        "--dataset", str(dataset),
        "--out-dir", str(case_dir),
        "--cycles", str(cycles),
        "--idle-s", str(idle_s),
        "--include-thumbnailers",
    ]
    if extra_args:
        cmd.extend(extra_args)

    print(f"[phase2] Running ablation: {name}...", flush=True)
    subprocess.run(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

    summary = summarize_metrics(case_dir / "metrics.csv")
    # Parse last mallinfo2 entry if present
    mi_path = case_dir / "mallinfo.jsonl"
    if mi_path.exists():
        mi_lines = [l for l in mi_path.read_text().splitlines() if l.strip()]
        if mi_lines:
            parsed = [json.loads(l) for l in mi_lines]
            peak_uord = max(x["uordblks"] for x in parsed) / (1024 * 1024)
            end_x = parsed[-1]
            summary["mallinfo_peak_live_mb"] = round(peak_uord, 2)
            summary["mallinfo_end_live_mb"] = round(end_x["uordblks"] / (1024 * 1024), 2)
            summary["mallinfo_end_free_retained_mb"] = round(end_x["fordblks"] / (1024 * 1024), 2)
            summary["mallinfo_end_arena_mb"] = round(end_x["arena"] / (1024 * 1024), 2)
            summary["mallinfo_end_hblkhd_mb"] = round(end_x["hblkhd"] / (1024 * 1024), 2)
    smaps_settled = case_dir / "smaps_settled.txt"
    if smaps_settled.exists():
        summary["smaps_settled"] = summarize_smaps(smaps_settled)

    print(
        f"  -> start={summary.get('start_rss_mb')} MB, peak={summary.get('peak_rss_mb')} MB "
        f"(+{summary.get('delta_peak_mb')}), settled={summary.get('end_rss_mb')} MB "
        f"(+{summary.get('delta_settled_mb')}), live_heap_end={summary.get('mallinfo_end_live_mb', '-')} MB, "
        f"cpu={summary.get('total_cpu_s')}s",
        flush=True,
    )
    return summary


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--dataset", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    out_root: Path = args.out_dir.resolve()
    out_root.mkdir(parents=True, exist_ok=True)
    jemalloc_so = str(Path(os.environ.get("AUDIT_JEMALLOC_LIB", "")) / "libjemalloc.so")

    cases: list[tuple[str, dict[str, str], list[str]]] = [
        ("00_baseline", {}, []),
        ("01_thumbnails_off", {"LOAF_AUDIT_DISABLE_THUMBNAILS": "1"}, []),
        ("02_ext_thumbnailers_off", {"LOAF_AUDIT_DISABLE_EXT_THUMBNAILERS": "1"}, []),
        ("03_size_lane_off", {"LOAF_AUDIT_DISABLE_SIZE_LANE": "1"}, []),
        ("04_extra_cols_on", {}, ["--view-mode", "list", "--extra-cols", "dimensions,duration,video_codec,pages,author"]),
        ("05_extra_cols_meta_off", {"LOAF_AUDIT_DISABLE_METADATA": "1"}, ["--view-mode", "list", "--extra-cols", "dimensions,duration,video_codec,pages,author"]),
        ("06_decode_strict_cap", {"LOAF_AUDIT_STRICT_DECODE_CAP": "1", "LOAF_AUDIT_ALLOC_LIMIT_MB": "16"}, []),
        ("07_qml_thumb_cache_off", {"LOAF_AUDIT_NO_QML_THUMB_CACHE": "1", "LOAF_AUDIT_PIXMAP_CACHE_KB": "4096"}, []),
        ("08_pixmap_cache_4mb", {"LOAF_AUDIT_PIXMAP_CACHE_KB": "4096"}, []),
        ("09_thumb_pool_1", {"LOAF_AUDIT_THUMB_POOL_THREADS": "1"}, []),
        ("10_thumb_pool_4", {"LOAF_AUDIT_THUMB_POOL_THREADS": "4"}, []),
        ("11_malloc_arena_1", {"MALLOC_ARENA_MAX": "1"}, []),
        ("12_malloc_arena_2", {"MALLOC_ARENA_MAX": "2"}, []),
        ("13_arena2_plus_trim", {"MALLOC_ARENA_MAX": "2", "LOAF_AUDIT_TRIM_ON_NAV": "1", "LOAF_AUDIT_TRIM_AFTER_THUMB": "1"}, []),
        ("14_software_renderer", {"QT_QUICK_BACKEND": "software"}, []),
        ("15_jemalloc_diagnostic", {"LD_PRELOAD": jemalloc_so} if Path(jemalloc_so).exists() else {}, []),
        ("16_media_only_no_100k", {}, ["--no-100k"]),
        ("17_combined_proposed", {
            "MALLOC_ARENA_MAX": "2",
            "LOAF_AUDIT_TRIM_ON_NAV": "1",
            "LOAF_AUDIT_TRIM_AFTER_THUMB": "1",
            "LOAF_AUDIT_NO_QML_THUMB_CACHE": "1",
            "LOAF_AUDIT_PIXMAP_CACHE_KB": "4096",
            "LOAF_AUDIT_DISABLE_SIZE_LANE": "1",
        }, []),
    ]

    results = {}
    for name, env_vars, extra_args in cases:
        idle = 20 if name in ("00_baseline", "17_combined_proposed") else 10
        results[name] = run_case(name, args.binary, args.dataset, out_root, env_vars, extra_args, cycles=1, idle_s=idle)

    # Multi-cycle soak (4 cycles) for leak slope
    results["18_soak_4cycles"] = run_case("18_soak_4cycles", args.binary, args.dataset, out_root, {}, [], cycles=4, idle_s=20)
    results["19_soak_4cycles_arena2_trim"] = run_case(
        "19_soak_4cycles_arena2_trim", args.binary, args.dataset, out_root,
        {"MALLOC_ARENA_MAX": "2", "LOAF_AUDIT_TRIM_ON_NAV": "1", "LOAF_AUDIT_TRIM_AFTER_THUMB": "1", "LOAF_AUDIT_NO_QML_THUMB_CACHE": "1"},
        [], cycles=4, idle_s=20,
    )

    (out_root / "ablation_summary.json").write_text(json.dumps(results, indent=2))
    print(f"[phase2] Saved {out_root / 'ablation_summary.json'}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
