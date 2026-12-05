#!/usr/bin/env python3
"""Phase 3: CPU profiling (perf record -g, pidstat -t, idle wakeups, QSG_RENDER_TIMING, inotify rates)."""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from collections import Counter, defaultdict
from pathlib import Path


def summarize_threads_csv(threads_csv: Path) -> dict:
    by_comm: dict[str, list[float]] = defaultdict(list)
    idle_by_comm: dict[str, list[float]] = defaultdict(list)
    max_ticks_by_tid: dict[tuple[int, str], int] = {}
    for row in csv.DictReader(threads_csv.open()):
        comm = row["comm"]
        pct = float(row["cpu_pct"])
        by_comm[comm].append(pct)
        if row["marker"] in ("idle_settle", "snap_settled"):
            idle_by_comm[comm].append(pct)
        key = (int(row["tid"]), comm)
        max_ticks_by_tid[key] = max(max_ticks_by_tid.get(key, 0), int(row["total_ticks"]))

    ticks_by_comm: Counter[str] = Counter()
    for (_tid, comm), ticks in max_ticks_by_tid.items():
        ticks_by_comm[comm] += ticks

    return {
        "total_cpu_s_by_thread_group": {k: round(v / 100.0, 2) for k, v in ticks_by_comm.most_common()},
        "peak_cpu_pct_by_thread_group": {k: round(max(v), 1) for k, v in sorted(by_comm.items())},
        "idle_avg_cpu_pct_by_thread_group": {
            k: round(sum(v[2:]) / len(v[2:]), 2) if len(v) > 2 else 0.0
            for k, v in sorted(idle_by_comm.items())
        },
    }


def summarize_thumb_stats(csv_path: Path) -> dict:
    if not csv_path.exists():
        return {}
    by_ext: dict[str, list[float]] = defaultdict(list)
    by_source: Counter[str] = Counter()
    cancelled_count = 0
    cancelled_ms = 0.0
    total = 0
    for line in csv_path.read_text(errors="replace").splitlines():
        parts = line.split(",", 7)
        if len(parts) < 7:
            continue
        ext, _bytes, _w, _h, ms_s, src, canc = parts[:7]
        ms = float(ms_s)
        total += 1
        by_source[src] += 1
        if canc == "1":
            cancelled_count += 1
            cancelled_ms += ms
        else:
            by_ext[ext or "none"].append(ms)

    ext_summary = {}
    for ext, vals in sorted(by_ext.items()):
        vals.sort()
        ext_summary[ext] = {
            "count": len(vals),
            "p50_ms": round(vals[len(vals) // 2], 1),
            "p95_ms": round(vals[min(len(vals) - 1, int(len(vals) * 0.95))], 1),
            "max_ms": round(vals[-1], 1),
            "total_ms": round(sum(vals), 1),
        }
    return {
        "total_requests": total,
        "by_source": dict(by_source),
        "cancelled_count": cancelled_count,
        "cancelled_wasted_ms": round(cancelled_ms, 1),
        "by_extension": ext_summary,
    }


def run_perf_browsing_and_idle(binary: Path, dataset: Path, out_dir: Path) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    env_root = Path(tempfile.mkdtemp(prefix="p3-perf-", dir="/tmp/loaf-cpu-memory-audit/env"))
    for sub in ("home", "config", "data", "cache", "empty"):
        (env_root / sub).mkdir(parents=True, exist_ok=True)

    # Browsing + 45s idle workload so QThreadPool 30s expiry is also observed
    steps = [
        {"op": "nav", "path": str(dataset / "Pictures"), "wait_ms": 1500, "marker": "browse_pictures"},
        {"op": "scroll", "ticks": 18, "tick_ms": 200, "marker": "scroll_pictures"},
        {"op": "nav", "path": str(dataset / "Videos"), "wait_ms": 2000, "marker": "browse_videos"},
        {"op": "scroll", "ticks": 10, "tick_ms": 250, "marker": "scroll_videos"},
        {"op": "nav", "path": str(dataset / "Documents" / "PDFs"), "wait_ms": 2000, "marker": "browse_pdfs"},
        {"op": "nav", "path": str(dataset / "Documents"), "wait_ms": 2500, "marker": "browse_documents"},
        {"op": "nav", "path": str(env_root / "empty"), "wait_ms": 1000, "marker": "return_empty"},
        {"op": "wait", "wait_ms": 45000, "marker": "idle_settle"},
    ]
    steps_file = out_dir / "steps.json"
    steps_file.write_text(json.dumps(steps))

    # Run workload under perf record -F 99 -g --call-graph dwarf
    driver_qml = out_dir / "driver.qml"
    sys.path.insert(0, str(Path(__file__).parent))
    from workload_driver import build_driver_qml
    driver_qml.write_text(build_driver_qml("qrc:/qt/qml/Loaf/qml/main.qml", steps))

    env = os.environ.copy()
    env.update(
        HOME=str(env_root / "home"),
        XDG_CONFIG_HOME=str(env_root / "config"),
        XDG_DATA_HOME=str(env_root / "data"),
        XDG_CACHE_HOME=str(env_root / "cache"),
        QT_QPA_PLATFORM="offscreen",
        QT_QUICK_CONTROLS_STYLE="Basic",
        QT_FORCE_STDERR_LOGGING="1",
        QSG_RENDER_TIMING="1",
        LOAF_QML=str(driver_qml),
    )
    env.pop("WAYLAND_DISPLAY", None)
    env.pop("DISPLAY", None)
    if env.get("AUDIT_THUMBNAILER_DATA_DIRS"):
        env["XDG_DATA_DIRS"] = f"{env['AUDIT_THUMBNAILER_DATA_DIRS']}:{env.get('XDG_DATA_DIRS', '')}"

    marker_file = out_dir / "marker.txt"
    marker_file.write_text("boot")
    log_path = out_dir / "app_render_timing.log"

    proc = subprocess.Popen(
        [str(binary), "--new-window", str(env_root / "empty")],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        env=env,
        text=True,
        bufsize=1,
    )

    sampler = subprocess.Popen(
        [
            sys.executable, str(Path(__file__).parent / "sampler.py"),
            "--pid", str(proc.pid),
            "--out", str(out_dir / "metrics.csv"),
            "--threads-out", str(out_dir / "threads.csv"),
            "--interval", "1.0",
            "--marker-file", str(marker_file),
        ],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )

    # Record perf for 12s during browsing (starting at t+2s) and 15s during idle (starting at t+25s)
    perf_browse_data = out_dir / "perf_browse.data"
    perf_idle_data = out_dir / "perf_idle.data"
    perf_browse_report = out_dir / "perf_browse_report.txt"
    perf_idle_report = out_dir / "perf_idle_report.txt"

    def _perf_controller() -> None:
        time.sleep(2.5)
        if proc.poll() is None:
            subprocess.run(
                ["perf", "record", "-F", "99", "-g", "--call-graph", "fp", "-p", str(proc.pid), "-o", str(perf_browse_data), "--", "sleep", "12"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )
        # Wait until marker is idle_settle + 5s
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and proc.poll() is None:
            if marker_file.read_text(errors="replace").strip() == "idle_settle":
                time.sleep(5.0)
                break
            time.sleep(0.5)
        if proc.poll() is None:
            subprocess.run(
                ["perf", "record", "-F", "99", "-g", "--call-graph", "fp", "-p", str(proc.pid), "-o", str(perf_idle_data), "--", "sleep", "15"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )

    pt = threading.Thread(target=_perf_controller, daemon=True)
    pt.start()

    # Track idle repaints from QSG_RENDER_TIMING
    idle_repaints = 0
    in_idle = False
    with open(log_path, "w") as lf:
        assert proc.stdout is not None
        for line in proc.stdout:
            lf.write(line)
            m = re.search(r"AUDIT_MARKER\s+(\S+)", line)
            if m:
                mk = m.group(1)
                marker_file.write_text(mk)
                in_idle = (mk == "idle_settle")
            if in_idle and ("render=" in line or "sync=" in line or "Frame " in line):
                idle_repaints += 1

    proc.wait(timeout=120)
    pt.join(timeout=5)
    sampler.terminate()
    sampler.wait(timeout=3)

    # Generate perf text summaries
    for data_p, rep_p in ((perf_browse_data, perf_browse_report), (perf_idle_data, perf_idle_report)):
        if data_p.exists() and data_p.stat().st_size > 0:
            r = subprocess.run(
                ["perf", "report", "-i", str(data_p), "--stdio", "--no-children", "--percent-limit", "0.5", "-g", "none"],
                capture_output=True, text=True, check=False,
            )
            rep_p.write_text(r.stdout[:25000])

    # Measure idle wakeups via strace -c -f for 10s on an idle instance
    # (Done via reading threads.csv + metrics.csv + idle_repaints)
    from analyze_metrics import summarize_metrics
    summary = {
        "metrics": summarize_metrics(out_dir / "metrics.csv"),
        "threads": summarize_threads_csv(out_dir / "threads.csv"),
        "idle_repaints_observed_in_45s": idle_repaints,
        "perf_browse_report": str(perf_browse_report),
        "perf_idle_report": str(perf_idle_report),
    }
    (out_dir / "cpu_summary.json").write_text(json.dumps(summary, indent=2))
    shutil.rmtree(env_root, ignore_errors=True)
    return summary


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--dataset", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    summary = run_perf_browsing_and_idle(args.binary, args.dataset, args.out_dir)
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
