#!/usr/bin/env python3
"""Direct-child perf record -g flame graph + idle wakeups/sec + inotify burst check."""
import json, os, shutil, subprocess, sys, tempfile, threading, time
from pathlib import Path

sys.path.insert(0, "/tmp/loaf-cpu-memory-audit/harness")
from workload_driver import build_driver_qml

OUT = Path("/tmp/loaf-cpu-memory-audit/results/p3_cpu")
OUT.mkdir(parents=True, exist_ok=True)
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
BIN = Path("/tmp/loaf-cpu-memory-audit/build-profile/loaf")

# 1. Direct-child perf record during active browsing (Pictures + Videos + PDFs + Documents)
er = Path(tempfile.mkdtemp(prefix="p3-perf2-", dir="/tmp/loaf-cpu-memory-audit/env"))
for sub in ("home", "config", "data", "cache", "empty"):
    (er / sub).mkdir(parents=True, exist_ok=True)
steps = [
    {"op": "nav", "path": str(DS / "Pictures"), "wait_ms": 1200, "marker": "pics"},
    {"op": "scroll", "ticks": 16, "tick_ms": 180, "marker": "scroll_pics"},
    {"op": "nav", "path": str(DS / "Videos"), "wait_ms": 1800, "marker": "vids"},
    {"op": "nav", "path": str(DS / "Documents" / "PDFs"), "wait_ms": 1800, "marker": "pdfs"},
    {"op": "nav", "path": str(DS / "Documents"), "wait_ms": 2000, "marker": "docs"},
    {"op": "nav", "path": str(DS / "Desktop" / "subtree_10k"), "wait_ms": 1800, "marker": "sub10k"},
]
qp = OUT / "perf_browse.qml"
qp.write_text(build_driver_qml("qrc:/qt/qml/Loaf/qml/main.qml", steps))
env = os.environ.copy()
env.update(
    HOME=str(er / "home"), XDG_CONFIG_HOME=str(er / "config"),
    XDG_DATA_HOME=str(er / "data"), XDG_CACHE_HOME=str(er / "cache"),
    QT_QPA_PLATFORM="offscreen", QT_QUICK_CONTROLS_STYLE="Basic",
    QT_FORCE_STDERR_LOGGING="1", LOAF_QML=str(qp),
)
env.pop("WAYLAND_DISPLAY", None); env.pop("DISPLAY", None)
if env.get("AUDIT_THUMBNAILER_DATA_DIRS"):
    env["XDG_DATA_DIRS"] = f"{env['AUDIT_THUMBNAILER_DATA_DIRS']}:{env.get('XDG_DATA_DIRS', '')}"

perf_data = OUT / "perf_browse_direct.data"
p = subprocess.run(
    ["perf", "record", "-F", "99", "-g", "--call-graph", "fp", "-o", str(perf_data), "--", str(BIN), "--new-window", str(er / "empty")],
    env=env, capture_output=True, text=True, timeout=60,
)
print("perf record rc=", p.returncode, "stderr=", p.stderr.strip()[-300:])
if perf_data.exists() and perf_data.stat().st_size > 0:
    rep = subprocess.run(
        ["perf", "report", "-i", str(perf_data), "--stdio", "--no-children", "--percent-limit", "0.5", "-g", "none"],
        capture_output=True, text=True,
    )
    (OUT / "perf_browse_report.txt").write_text(rep.stdout)
    rep_g = subprocess.run(
        ["perf", "report", "-i", str(perf_data), "--stdio", "--percent-limit", "1.5", "-g", "graph,1.5,caller"],
        capture_output=True, text=True,
    )
    (OUT / "perf_browse_callgraph.txt").write_text(rep_g.stdout[:30000])
    print("=== PERF TOP SELF FUNCTIONS (browsing) ===")
    print("\n".join(rep.stdout.splitlines()[:45]))
shutil.rmtree(er, ignore_errors=True)

# 2. Idle wakeups/sec + inotify burst test
er2 = Path(tempfile.mkdtemp(prefix="p3-idle-", dir="/tmp/loaf-cpu-memory-audit/env"))
for sub in ("home", "config", "data", "cache", "watchdir"):
    (er2 / sub).mkdir(parents=True, exist_ok=True)
idle_steps = [
    {"op": "nav", "path": str(er2 / "watchdir"), "wait_ms": 2000, "marker": "ready"},
    {"op": "wait", "wait_ms": 16000, "marker": "idle_window"},
]
qp2 = OUT / "idle_wakeups.qml"
qp2.write_text(build_driver_qml("qrc:/qt/qml/Loaf/qml/main.qml", idle_steps))
env2 = os.environ.copy()
env2.update(
    HOME=str(er2 / "home"), XDG_CONFIG_HOME=str(er2 / "config"),
    XDG_DATA_HOME=str(er2 / "data"), XDG_CACHE_HOME=str(er2 / "cache"),
    QT_QPA_PLATFORM="offscreen", QT_QUICK_CONTROLS_STYLE="Basic",
    QT_FORCE_STDERR_LOGGING="1", LOAF_QML=str(qp2),
)
env2.pop("WAYLAND_DISPLAY", None); env2.pop("DISPLAY", None)
idle_trace = OUT / "idle_wakeups.strace"
subprocess.run(
    ["strace", "-f", "-tt", "-e", "trace=ppoll,poll,epoll_wait,futex,write,read,getdents64,execve", "-o", str(idle_trace),
     str(BIN), "--new-window", str(er2 / "watchdir")],
    env=env2, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=40,
)
in_idle = False
idle_polls = idle_reads = idle_getdents = idle_execve = 0
for line in idle_trace.read_text(errors="replace").splitlines():
    if "AUDIT_MARKER idle_window" in line:
        in_idle = True; continue
    if "AUDIT_MARKER done" in line:
        break
    if not in_idle:
        continue
    if "ppoll(" in line or "poll(" in line or "epoll_wait(" in line:
        idle_polls += 1
    elif "getdents64(" in line:
        idle_getdents += 1
    elif "execve(" in line:
        idle_execve += 1
print(f"\n=== IDLE WAKEUPS (16s window) === polls={idle_polls} ({idle_polls/16.0:.2f}/s) getdents={idle_getdents} execve={idle_execve}")

# 3. Inotify burst test: create 500 files rapidly while watching watchdir, count rescans (getdents64)
burst_steps = [
    {"op": "nav", "path": str(er2 / "watchdir"), "wait_ms": 1500, "marker": "burst_ready"},
    {"op": "wait", "wait_ms": 4000, "marker": "burst_window"},
]
qp3 = OUT / "inotify_burst.qml"
qp3.write_text(build_driver_qml("qrc:/qt/qml/Loaf/qml/main.qml", burst_steps))
env3 = env2.copy()
env3["LOAF_QML"] = str(qp3)
burst_trace = OUT / "inotify_burst.strace"

def _create_burst():
    time.sleep(3.5)
    for i in range(500):
        (er2 / "watchdir" / f"burst_{i:04d}.txt").write_bytes(b"x")
        if i % 50 == 0:
            time.sleep(0.02)

bt = threading.Thread(target=_create_burst, daemon=True)
bt.start()
subprocess.run(
    ["strace", "-f", "-tt", "-e", "trace=read,getdents64,write", "-o", str(burst_trace),
     str(BIN), "--new-window", str(er2 / "watchdir")],
    env=env3, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30,
)
bt.join(timeout=5)
in_b = False
b_getdents = 0
for line in burst_trace.read_text(errors="replace").splitlines():
    if "AUDIT_MARKER burst_window" in line:
        in_b = True; continue
    if "AUDIT_MARKER done" in line:
        break
    if in_b and "getdents64(" in line:
        b_getdents += 1
print(f"=== INOTIFY 500-FILE BURST (4s window) === getdents64_calls={b_getdents} (coalesced rescans ~{b_getdents//2})")
shutil.rmtree(er2, ignore_errors=True)
