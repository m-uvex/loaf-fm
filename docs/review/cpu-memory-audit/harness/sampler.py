#!/usr/bin/env python3
"""1 Hz whole-process-tree sampler for Loaf-FM CPU & memory audit.

Samples main PID + all descendant processes from /proc:
- /proc/<pid>/smaps_rollup (Rss, Pss, Anonymous, File, Shmem, Swap)
- /proc/<pid>/status (Threads, VmRSS, VmHWM)
- /proc/<pid>/fd count
- /proc/<pid>/stat & /proc/<pid>/task/*/stat CPU ticks
- Child process inventory, RSS, and CPU
- Cgroup memory.current (if readable)
"""

from __future__ import annotations

import argparse
import csv
import os
import signal
import sys
import time
from pathlib import Path


CLK_TCK = os.sysconf(os.sysconf_names["SC_CLK_TCK"])


def read_text(path: Path) -> str:
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def parse_smaps_rollup(pid: int) -> dict[str, int]:
    out = {"rss_kb": 0, "pss_kb": 0, "anon_kb": 0, "file_kb": 0, "shmem_kb": 0, "swap_kb": 0}
    txt = read_text(Path(f"/proc/{pid}/smaps_rollup"))
    if not txt:
        return out
    rss_file = 0
    for line in txt.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        key = parts[0]
        try:
            val = int(parts[1])
        except ValueError:
            continue
        if key == "Rss:":
            out["rss_kb"] = val
        elif key == "Pss:":
            out["pss_kb"] = val
        elif key == "Anonymous:":
            out["anon_kb"] = val
        elif key == "Shared_Clean:" or key == "Shared_Dirty:" or key == "Private_Clean:" or key == "Private_Dirty:":
            pass
        elif key == "Pss_File:":
            rss_file = val
        elif key == "Pss_Shmem:":
            out["shmem_kb"] = val
        elif key == "Swap:":
            out["swap_kb"] = val
    # Derive file-backed RSS cleanly from /proc/<pid>/status RssFile & RssShmem for exact split
    status = read_text(Path(f"/proc/{pid}/status"))
    for line in status.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        if parts[0] == "RssAnon:":
            out["anon_kb"] = int(parts[1])
        elif parts[0] == "RssFile:":
            out["file_kb"] = int(parts[1])
        elif parts[0] == "RssShmem:":
            out["shmem_kb"] = int(parts[1])
        elif parts[0] == "VmRSS:" and out["rss_kb"] == 0:
            out["rss_kb"] = int(parts[1])
    if out["file_kb"] == 0 and rss_file > 0:
        out["file_kb"] = rss_file
    return out


def parse_status(pid: int) -> tuple[int, int]:
    threads = 0
    vmhwm = 0
    for line in read_text(Path(f"/proc/{pid}/status")).splitlines():
        parts = line.split()
        if len(parts) >= 2:
            if parts[0] == "Threads:":
                threads = int(parts[1])
            elif parts[0] == "VmHWM:":
                vmhwm = int(parts[1])
    return threads, vmhwm


def count_fds(pid: int) -> int:
    try:
        return len(os.listdir(f"/proc/{pid}/fd"))
    except OSError:
        return 0


def read_cpu_ticks(stat_path: Path) -> tuple[int, int, str]:
    txt = read_text(stat_path)
    if not txt:
        return 0, 0, ""
    rparen = txt.rfind(")")
    lparen = txt.find("(")
    if lparen < 0 or rparen < 0:
        return 0, 0, ""
    comm = txt[lparen + 1 : rparen]
    fields = txt[rparen + 2 :].split()
    if len(fields) < 13:
        return 0, 0, comm
    # fields[11]=utime, fields[12]=stime (1-based 14 & 15)
    return int(fields[11]), int(fields[12]), comm


def list_descendants(root_pid: int) -> list[int]:
    children_map: dict[int, list[int]] = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        txt = read_text(Path(f"/proc/{pid}/stat"))
        if not txt:
            continue
        rparen = txt.rfind(")")
        if rparen < 0:
            continue
        fields = txt[rparen + 2 :].split()
        if len(fields) < 2:
            continue
        try:
            ppid = int(fields[1])
        except ValueError:
            continue
        children_map.setdefault(ppid, []).append(pid)

    desc: list[int] = []
    stack = list(children_map.get(root_pid, []))
    seen = {root_pid}
    while stack:
        p = stack.pop()
        if p in seen:
            continue
        seen.add(p)
        desc.append(p)
        stack.extend(children_map.get(p, []))
    return desc


def read_cgroup_mem_kb(pid: int) -> int:
    cg = read_text(Path(f"/proc/{pid}/cgroup"))
    for line in cg.splitlines():
        if line.startswith("0::"):
            rel = line[3:].lstrip("/")
            p = Path("/sys/fs/cgroup") / rel / "memory.current"
            val = read_text(p).strip()
            if val.isdigit():
                return int(val) // 1024
    return -1


def sample_process_tree(
    pid: int,
    csv_path: Path,
    threads_csv_path: Path | None = None,
    interval: float = 1.0,
    marker_file: Path | None = None,
) -> None:
    stop = False

    def _handle(_sig: int, _frame: object) -> None:
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, _handle)
    signal.signal(signal.SIGINT, _handle)

    csv_path.parent.mkdir(parents=True, exist_ok=True)
    f_main = open(csv_path, "w", newline="")
    writer = csv.writer(f_main)
    writer.writerow([
        "elapsed_s", "marker", "pid", "rss_kb", "pss_kb", "anon_kb", "file_kb",
        "shmem_kb", "swap_kb", "vmhwm_kb", "threads", "fds",
        "cpu_pct", "utime_ticks", "stime_ticks",
        "child_count", "children_rss_kb", "children_names", "cgroup_mem_kb",
    ])

    f_thr = open(threads_csv_path, "w", newline="") if threads_csv_path else None
    thr_writer = csv.writer(f_thr) if f_thr else None
    if thr_writer:
        thr_writer.writerow(["elapsed_s", "marker", "tid", "comm", "cpu_pct", "total_ticks"])

    t0 = time.monotonic()
    prev_ticks: int | None = None
    prev_time: float | None = None
    prev_thr_ticks: dict[int, int] = {}

    try:
        while not stop:
            now = time.monotonic()
            if not Path(f"/proc/{pid}").exists():
                break
            marker = ""
            if marker_file and marker_file.exists():
                marker = read_text(marker_file).strip()

            mem = parse_smaps_rollup(pid)
            threads, vmhwm = parse_status(pid)
            fds = count_fds(pid)
            ut, st, _ = read_cpu_ticks(Path(f"/proc/{pid}/stat"))
            tot = ut + st
            if prev_ticks is not None and prev_time is not None and now > prev_time:
                dt = now - prev_time
                cpu_pct = ((tot - prev_ticks) / CLK_TCK) / dt * 100.0
            else:
                cpu_pct = 0.0

            # Per-thread breakdown
            if thr_writer:
                try:
                    tids = [int(x) for x in os.listdir(f"/proc/{pid}/task") if x.isdigit()]
                except OSError:
                    tids = []
                for tid in tids:
                    tu, ts, tcomm = read_cpu_ticks(Path(f"/proc/{pid}/task/{tid}/stat"))
                    ttot = tu + ts
                    if tid in prev_thr_ticks and prev_time is not None and now > prev_time:
                        tcpct = ((ttot - prev_thr_ticks[tid]) / CLK_TCK) / (now - prev_time) * 100.0
                    else:
                        tcpct = 0.0
                    prev_thr_ticks[tid] = ttot
                    thr_writer.writerow([f"{now - t0:.2f}", marker, tid, tcomm, f"{tcpct:.1f}", ttot])

            prev_ticks = tot
            prev_time = now

            children = list_descendants(pid)
            c_rss = 0
            c_names: list[str] = []
            for cpid in children:
                cm = parse_smaps_rollup(cpid)
                c_rss += cm["rss_kb"]
                _, _, cname = read_cpu_ticks(Path(f"/proc/{cpid}/stat"))
                if cname:
                    c_names.append(f"{cname}:{cpid}({cm['rss_kb']}k)")

            cg_kb = read_cgroup_mem_kb(pid)

            writer.writerow([
                f"{now - t0:.2f}", marker, pid,
                mem["rss_kb"], mem["pss_kb"], mem["anon_kb"], mem["file_kb"],
                mem["shmem_kb"], mem["swap_kb"], vmhwm, threads, fds,
                f"{cpu_pct:.1f}", ut, st,
                len(children), c_rss, ";".join(c_names), cg_kb,
            ])
            f_main.flush()
            if f_thr:
                f_thr.flush()

            sleep_for = interval - (time.monotonic() - now)
            if sleep_for > 0:
                time.sleep(sleep_for)
    finally:
        f_main.close()
        if f_thr:
            f_thr.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Sample a process tree at 1 Hz")
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--threads-out", type=Path, default=None)
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument("--marker-file", type=Path, default=None)
    args = parser.parse_args()
    sample_process_tree(args.pid, args.out, args.threads_out, args.interval, args.marker_file)
    return 0


if __name__ == "__main__":
    sys.exit(main())
