#!/usr/bin/env python3
"""Analysis helpers for Loaf-FM CPU & memory audit CSVs, smaps, and strace logs."""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path


def summarize_metrics(csv_path: Path) -> dict:
    rows = list(csv.DictReader(csv_path.open()))
    if not rows:
        return {"error": "empty csv"}
    rss = [int(r["rss_kb"]) / 1024.0 for r in rows]
    pss = [int(r["pss_kb"]) / 1024.0 for r in rows]
    anon = [int(r["anon_kb"]) / 1024.0 for r in rows]
    file_mb = [int(r["file_kb"]) / 1024.0 for r in rows]
    shmem = [int(r["shmem_kb"]) / 1024.0 for r in rows]
    threads = [int(r["threads"]) for r in rows]
    fds = [int(r["fds"]) for r in rows]
    cpu = [float(r["cpu_pct"]) for r in rows]
    c_rss = [int(r["children_rss_kb"]) / 1024.0 for r in rows]
    c_cnt = [int(r["child_count"]) for r in rows]

    # Startup = first row with marker startup/snap_startup or row 1
    start_idx = 0
    for i, r in enumerate(rows):
        if r["marker"] in ("startup", "snap_startup"):
            start_idx = i
            break
    if start_idx == 0 and len(rows) > 1:
        start_idx = 1

    # Idle rows = marker == idle_settle or snap_settled
    idle_rows = [r for r in rows if r["marker"] in ("idle_settle", "snap_settled")]
    idle_cpu = [float(r["cpu_pct"]) for r in idle_rows[2:]] if len(idle_rows) > 2 else [float(r["cpu_pct"]) for r in idle_rows]

    peak_idx = max(range(len(rss)), key=lambda i: rss[i])
    total_ticks = (int(rows[-1]["utime_ticks"]) + int(rows[-1]["stime_ticks"])) if rows else 0
    clk_tck = 100.0
    try:
        import os
        clk_tck = float(os.sysconf(os.sysconf_names["SC_CLK_TCK"]))
    except Exception:
        pass

    # Cycle-end RSS if soak
    cycle_ends = {}
    for r in rows:
        m = re.match(r"snap_after_cycle_(\d+)", r["marker"])
        if m:
            cycle_ends[int(m.group(1))] = round(int(r["rss_kb"]) / 1024.0, 2)

    # Distinct child names observed
    child_names: Counter[str] = Counter()
    for r in rows:
        if r["children_names"]:
            for part in r["children_names"].split(";"):
                name = part.split(":")[0]
                if name:
                    child_names[name] += 1

    return {
        "samples": len(rows),
        "duration_s": float(rows[-1]["elapsed_s"]),
        "start_rss_mb": round(rss[start_idx], 2),
        "start_anon_mb": round(anon[start_idx], 2),
        "start_file_mb": round(file_mb[start_idx], 2),
        "peak_rss_mb": round(rss[peak_idx], 2),
        "peak_pss_mb": round(max(pss), 2),
        "peak_anon_mb": round(max(anon), 2),
        "peak_file_mb": round(max(file_mb), 2),
        "peak_shmem_mb": round(max(shmem), 2),
        "peak_marker": rows[peak_idx]["marker"],
        "end_rss_mb": round(rss[-1], 2),
        "end_pss_mb": round(pss[-1], 2),
        "end_anon_mb": round(anon[-1], 2),
        "end_file_mb": round(file_mb[-1], 2),
        "end_shmem_mb": round(shmem[-1], 2),
        "delta_peak_mb": round(rss[peak_idx] - rss[start_idx], 2),
        "delta_settled_mb": round(rss[-1] - rss[start_idx], 2),
        "max_threads": max(threads),
        "end_threads": threads[-1],
        "max_fds": max(fds),
        "end_fds": fds[-1],
        "total_cpu_s": round(total_ticks / clk_tck, 2),
        "peak_cpu_pct": round(max(cpu), 1),
        "idle_avg_cpu_pct": round(sum(idle_cpu) / len(idle_cpu), 2) if idle_cpu else 0.0,
        "max_children": max(c_cnt),
        "peak_children_rss_mb": round(max(c_rss), 2),
        "children_seen": dict(child_names),
        "cycle_end_rss_mb": cycle_ends,
    }


def categorize_smap_name(name: str) -> str:
    if not name or name == "[anon]":
        return "anon_mmap_arenas"
    if name == "[heap]":
        return "glibc_main_heap"
    if name.startswith("[stack"):
        return "stacks"
    if "/dev/dri" in name or "dmabuf" in name or "mesa" in name or "vulkan" in name or "nvidia" in name or "amdgpu" in name:
        return "gpu_dri_driver"
    if "memfd:" in name or "/dev/shm" in name or "wayland" in name or "wl_shm" in name:
        return "shmem_memfd_wayland"
    if name.endswith(".ttf") or name.endswith(".otf") or "fontconfig" in name or "/fonts/" in name:
        return "fonts_fontconfig"
    if ".so" in name:
        if "Qt6" in name or "qtbase" in name or "qtdeclarative" in name or "qt" in name.lower():
            return "qt_shared_libs"
        return "other_shared_libs"
    if "loaf" in name:
        return "loaf_binary"
    return "other_file_mappings"


def summarize_smaps(smaps_path: Path) -> dict[str, dict[str, float]]:
    totals: dict[str, dict[str, int]] = defaultdict(lambda: {"rss_kb": 0, "pss_kb": 0, "anon_kb": 0, "dirty_kb": 0})
    cur_cat = "anon_mmap_arenas"
    header_re = re.compile(r"^[0-9a-f]+-[0-9a-f]+\s+\S+\s+[0-9a-f]+\s+[0-9a-f]+:[0-9a-f]+\s+\d+\s*(.*)$")
    for line in smaps_path.read_text(errors="replace").splitlines():
        m = header_re.match(line)
        if m:
            cur_cat = categorize_smap_name(m.group(1).strip())
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        k = parts[0]
        try:
            v = int(parts[1])
        except ValueError:
            continue
        if k == "Rss:":
            totals[cur_cat]["rss_kb"] += v
        elif k == "Pss:":
            totals[cur_cat]["pss_kb"] += v
        elif k == "Anonymous:":
            totals[cur_cat]["anon_kb"] += v
        elif k in ("Private_Dirty:", "Shared_Dirty:"):
            totals[cur_cat]["dirty_kb"] += v

    return {
        cat: {k.replace("_kb", "_mb"): round(val / 1024.0, 2) for k, val in vals.items()}
        for cat, vals in sorted(totals.items(), key=lambda kv: -kv[1]["rss_kb"])
    }


def summarize_strace(strace_path: Path, base_dir: str) -> dict:
    base_dir = base_dir.rstrip("/")
    base_parts = len(Path(base_dir).parts) if base_dir else 0
    dirs_opened: set[str] = set()
    beyond_dirs: set[str] = set()
    stat_count = 0
    beyond_stat_count = 0
    getdents_count = 0
    inotify_add: list[str] = []
    inotify_rm = 0
    execves: list[str] = []
    max_depth = 0
    bytes_read = 0

    for line in strace_path.read_text(errors="replace").splitlines():
        if "getdents64(" in line:
            getdents_count += 1
        elif "inotify_add_watch(" in line:
            m = re.search(r'inotify_add_watch\([^,]+,\s*"([^"]+)"', line)
            if m:
                inotify_add.append(m.group(1))
        elif "inotify_rm_watch(" in line:
            inotify_rm += 1
        elif "execve(" in line and "= 0" in line:
            m = re.search(r'execve\("([^"]+)",\s*(\[[^\]]*\])', line)
            if m:
                execves.append(f"{m.group(1)} {m.group(2)}")
        elif "openat(" in line and "O_DIRECTORY" in line and "= -" not in line:
            m = re.search(r'openat\([^,]+,\s*"([^"]+)"', line)
            if m:
                p = m.group(1)
                dirs_opened.add(p)
                if base_dir and p.startswith(base_dir + "/"):
                    depth = len(Path(p).parts) - base_parts
                    if depth > max_depth:
                        max_depth = depth
                    beyond_dirs.add(p)
        elif re.search(r"\b(newfstatat|statx|lstat|stat)\(", line):
            stat_count += 1
            m = re.search(r'"([^"]+)"', line)
            if m and base_dir and m.group(1).startswith(base_dir + "/"):
                p = m.group(1)
                depth = len(Path(p).parts) - base_parts
                if depth > 1:
                    beyond_stat_count += 1
                    if depth > max_depth:
                        max_depth = depth
        elif re.search(r"\bread\(", line):
            m = re.search(r"\)\s*=\s*(\d+)\b", line)
            if m:
                bytes_read += int(m.group(1))

    return {
        "dirs_opened_total": len(dirs_opened),
        "dirs_opened_beyond_displayed": len(beyond_dirs),
        "sample_beyond_dirs": sorted(beyond_dirs)[:10],
        "getdents64_calls": getdents_count,
        "stat_calls_total": stat_count,
        "stat_calls_beyond_depth1": beyond_stat_count,
        "max_depth_below_displayed": max_depth,
        "inotify_add_count": len(inotify_add),
        "inotify_add_paths": inotify_add,
        "inotify_rm_count": inotify_rm,
        "execve_count": len(execves),
        "execves": execves[:30],
        "bytes_read_mb": round(bytes_read / (1024.0 * 1024.0), 2),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)
    p1 = sub.add_parser("metrics")
    p1.add_argument("csv_path", type=Path)
    p2 = sub.add_parser("smaps")
    p2.add_argument("smaps_path", type=Path)
    p3 = sub.add_parser("strace")
    p3.add_argument("strace_path", type=Path)
    p3.add_argument("--base-dir", type=str, default="")
    args = parser.parse_args()

    if args.cmd == "metrics":
        print(json.dumps(summarize_metrics(args.csv_path), indent=2))
    elif args.cmd == "smaps":
        print(json.dumps(summarize_smaps(args.smaps_path), indent=2))
    elif args.cmd == "strace":
        print(json.dumps(summarize_strace(args.strace_path, args.base_dir), indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
