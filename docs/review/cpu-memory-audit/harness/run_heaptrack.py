#!/usr/bin/env python3
import json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

sys.path.insert(0, "/tmp/loaf-cpu-memory-audit/harness")
from workload_driver import build_driver_qml, build_standard_cycle

OUT = Path("/tmp/loaf-cpu-memory-audit/results/p2_heaptrack")
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
BIN = Path("/tmp/loaf-cpu-memory-audit/build-profile/loaf")

env_root = Path(tempfile.mkdtemp(prefix="p2-ht-", dir="/tmp/loaf-cpu-memory-audit/env"))
for sub in ("home", "config", "data", "cache", "empty"):
    (env_root / sub).mkdir(parents=True, exist_ok=True)

steps = build_standard_cycle(DS, 0, include_100k=True)
steps.append({"op": "nav", "path": str(env_root / "empty"), "wait_ms": 1000, "marker": "return_empty"})
steps.append({"op": "wait", "wait_ms": 5000, "marker": "idle_settle"})
qml_path = OUT / "driver.qml"
qml_path.write_text(build_driver_qml("qrc:/qt/qml/Loaf/qml/main.qml", steps))

env = os.environ.copy()
env.update(
    HOME=str(env_root / "home"),
    XDG_CONFIG_HOME=str(env_root / "config"),
    XDG_DATA_HOME=str(env_root / "data"),
    XDG_CACHE_HOME=str(env_root / "cache"),
    QT_QPA_PLATFORM="offscreen",
    QT_QUICK_CONTROLS_STYLE="Basic",
    QT_FORCE_STDERR_LOGGING="1",
    LOAF_QML=str(qml_path),
)
env.pop("WAYLAND_DISPLAY", None)
env.pop("DISPLAY", None)
if env.get("AUDIT_THUMBNAILER_DATA_DIRS"):
    env["XDG_DATA_DIRS"] = f"{env['AUDIT_THUMBNAILER_DATA_DIRS']}:{env.get('XDG_DATA_DIRS', '')}"

ht_out = OUT / "heaptrack.loaf"
subprocess.run(
    ["heaptrack", "-o", str(ht_out), str(BIN), "--new-window", str(env_root / "empty")],
    env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=240, check=False,
)
# Find generated .zst or .gz file
traces = sorted(OUT.glob("heaptrack.loaf*"))
if traces:
    trace = traces[-1]
    rep = subprocess.run(
        ["heaptrack_print", "-p", "-l", "-T", "-n", "15", str(trace)],
        capture_output=True, text=True, timeout=120, check=False,
    )
    (OUT / "heaptrack_report.txt").write_text(rep.stdout)
    print(rep.stdout[:6000])
else:
    print("No heaptrack output found")
shutil.rmtree(env_root, ignore_errors=True)
