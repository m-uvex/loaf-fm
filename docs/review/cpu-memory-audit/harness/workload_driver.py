#!/usr/bin/env python3
"""Unified scripted navigation workload driver for Loaf-FM (C++26 & Rust 0.5.1).

Drives the unmodified embedded main.qml via LOAF_QML wrapper, coordinates the
1 Hz process-tree sampler, records phase markers, and captures /proc/<pid>/smaps
snapshots at startup, end of browsing, and post-settle idle.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path


def build_driver_qml(main_url: str, steps: list[dict], view_mode: str = "grid") -> str:
    steps_json = json.dumps(steps)
    return f"""import QtQuick

QtObject {{
    id: driverRoot
    property var win: null
    property var steps: {steps_json}
    property int stepIndex: 0
    property int scrollTick: 0
    property int scrollMaxTicks: 0

    Component.onCompleted: {{
        var comp = Qt.createComponent("{main_url}");
        if (comp.status !== Component.Ready) {{
            console.log("AUDIT_ERROR component:", comp.errorString());
            Qt.quit();
            return;
        }}
        win = comp.createObject(null);
        if (!win) {{
            console.log("AUDIT_ERROR createObject returned null");
            Qt.quit();
            return;
        }}
        win.width = 1280;
        win.height = 820;
        console.log("AUDIT_MARKER startup");
        bootTimer.start();
    }}

    property Timer bootTimer: Timer {{
        interval: 1500
        repeat: false
        onTriggered: {{
            if (win && win.activePane && win.activePane.engine) {{
                if ("{view_mode}" === "list" && win.activePane.engine.set_view)
                    win.activePane.engine.set_view("list");
            }}
            runNextStep();
        }}
    }}

    property Timer stepTimer: Timer {{
        interval: 500
        repeat: false
        onTriggered: runNextStep()
    }}

    property Timer scrollTimer: Timer {{
        interval: 180
        repeat: true
        onTriggered: {{
            var pane = win ? win.activePane : null;
            var view = pane ? (pane.gridView || pane.listView) : null;
            if (!view || scrollTick >= scrollMaxTicks) {{
                scrollTimer.stop();
                stepTimer.interval = 400;
                stepTimer.start();
                return;
            }}
            var maxY = Math.max(0, view.contentHeight - view.height);
            var frac = scrollMaxTicks > 1 ? (scrollTick / (scrollMaxTicks - 1)) : 1.0;
            view.contentY = Math.round(maxY * frac);
            scrollTick++;
        }}
    }}

    function runNextStep() {{
        if (stepIndex >= steps.length) {{
            console.log("AUDIT_MARKER done");
            Qt.quit();
            return;
        }}
        var s = steps[stepIndex++];
        var marker = s.marker || s.op;
        console.log("AUDIT_MARKER " + marker);
        var pane = win ? win.activePane : null;
        var eng = pane ? pane.engine : null;

        if (s.op === "nav" && eng) {{
            eng.set_path(s.path);
        }} else if (s.op === "back" && eng) {{
            eng.go_back();
        }} else if (s.op === "forward" && eng) {{
            eng.go_forward();
        }} else if (s.op === "scroll") {{
            scrollTick = 0;
            scrollMaxTicks = s.ticks || 12;
            scrollTimer.interval = s.tick_ms || 180;
            scrollTimer.start();
            return;
        }} else if (s.op === "select_row" && pane) {{
            pane.selectRow(s.row || 0, false, false);
        }} else if (s.op === "select_path" && pane && eng) {{
            var r = eng.row_of(s.path);
            if (r >= 0)
                pane.selectRow(r, false, false);
        }} else if (s.op === "open_row" && pane) {{
            pane.openRow(s.row || 0);
        }} else if (s.op === "clear_sel" && pane) {{
            pane.clearSelection();
        }} else if (s.op === "new_tab" && win && win.newTab) {{
            win.newTab(s.path);
        }} else if (s.op === "switch_tab" && win && win.switchTab) {{
            win.switchTab(s.index || 0);
        }} else if (s.op === "close_tab" && win && win.closeTab) {{
            win.closeTab(s.index || 0);
        }} else if (s.op === "quick_look" && win && win.openQuickLook) {{
            win.openQuickLook(s.path);
        }} else if (s.op === "close_quick_look" && win && win.closeQuickLook) {{
            win.closeQuickLook();
        }} else if (s.op === "properties" && win && win.showProperties) {{
            win.showProperties([s.path]);
        }} else if (s.op === "set_extra_cols" && eng && eng.set_extra_columns) {{
            eng.set_extra_columns(JSON.stringify(s.cols || []));
        }} else if (s.op === "set_view" && eng && eng.set_view) {{
            eng.set_view(s.mode || "grid");
        }} else if (s.op === "snapshot") {{
            console.log("AUDIT_SNAPSHOT " + (s.name || "snap"));
        }} else if (s.op === "wait") {{
            // pure wait
        }}

        stepTimer.interval = s.wait_ms || 800;
        stepTimer.start();
    }}
}}
"""


def build_standard_cycle(ds: Path, cycle_idx: int, include_100k: bool = True, extra_cols: list[str] | None = None) -> list[dict]:
    p = f"c{cycle_idx}_"
    steps: list[dict] = []
    if extra_cols:
        steps.append({"op": "set_extra_cols", "cols": extra_cols, "wait_ms": 300, "marker": f"{p}set_extra_cols"})

    # 1. Pictures: open, scroll thoroughly through 1200+ images (24MP/48MP/PNG/WebP), enter CameraRoll, go back
    steps.extend([
        {"op": "nav", "path": str(ds / "Pictures"), "wait_ms": 1500, "marker": f"{p}open_Pictures"},
        {"op": "scroll", "ticks": 22, "tick_ms": 220, "marker": f"{p}scroll_Pictures"},
        {"op": "select_path", "path": str(ds / "Pictures" / "CameraRoll"), "wait_ms": 800, "marker": f"{p}select_CameraRoll"},
        {"op": "nav", "path": str(ds / "Pictures" / "CameraRoll"), "wait_ms": 1200, "marker": f"{p}enter_CameraRoll"},
        {"op": "scroll", "ticks": 12, "tick_ms": 200, "marker": f"{p}scroll_CameraRoll"},
        {"op": "back", "wait_ms": 800, "marker": f"{p}back_Pictures"},
    ])

    # 2. Videos: open in new tab, scroll through clips (H264/HEVC/VP9/AV1/rotated/large), enter Audio
    steps.extend([
        {"op": "new_tab", "path": str(ds / "Videos"), "wait_ms": 2000, "marker": f"{p}tab_Videos"},
        {"op": "scroll", "ticks": 14, "tick_ms": 300, "marker": f"{p}scroll_Videos"},
        {"op": "nav", "path": str(ds / "Videos" / "Audio"), "wait_ms": 800, "marker": f"{p}enter_Audio"},
        {"op": "back", "wait_ms": 600, "marker": f"{p}back_Videos"},
    ])

    # 3. Downloads: switch/nav, scroll mixed images/videos/PDFs/archives/ISOs
    steps.extend([
        {"op": "nav", "path": str(ds / "Downloads"), "wait_ms": 1500, "marker": f"{p}open_Downloads"},
        {"op": "scroll", "ticks": 14, "tick_ms": 220, "marker": f"{p}scroll_Downloads"},
    ])

    # 4. Documents: open, click PDFs, enter PDFs, scroll, enter deep-tree, enter many-subfolders, optionally 100k
    steps.extend([
        {"op": "nav", "path": str(ds / "Documents"), "wait_ms": 1200, "marker": f"{p}open_Documents"},
        {"op": "nav", "path": str(ds / "Documents" / "PDFs"), "wait_ms": 1800, "marker": f"{p}enter_PDFs"},
        {"op": "scroll", "ticks": 12, "tick_ms": 280, "marker": f"{p}scroll_PDFs"},
        {"op": "nav", "path": str(ds / "Documents" / "deep-tree" / "level_00" / "level_01"), "wait_ms": 700, "marker": f"{p}enter_deep"},
        {"op": "nav", "path": str(ds / "Documents" / "many-subfolders"), "wait_ms": 1200, "marker": f"{p}enter_many_subfolders"},
        {"op": "nav", "path": str(ds / "Documents" / "symlink-loops"), "wait_ms": 700, "marker": f"{p}enter_symlinks"},
    ])
    if include_100k:
        steps.extend([
            {"op": "nav", "path": str(ds / "Documents" / "hundred-k"), "wait_ms": 1500, "marker": f"{p}enter_100k"},
            {"op": "scroll", "ticks": 8, "tick_ms": 150, "marker": f"{p}scroll_100k"},
        ])

    # 5. Desktop + Quick Look + Properties + Tab switching
    steps.extend([
        {"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 1000, "marker": f"{p}open_Desktop"},
        {"op": "select_path", "path": str(ds / "Desktop" / "subtree_10k"), "wait_ms": 1000, "marker": f"{p}click_subtree_10k"},
        {"op": "quick_look", "path": str(ds / "Pictures" / "PHOTO_24MP_000.jpg"), "wait_ms": 1000, "marker": f"{p}quick_look_img"},
        {"op": "close_quick_look", "wait_ms": 400, "marker": f"{p}close_quick_look"},
        {"op": "switch_tab", "index": 0, "wait_ms": 700, "marker": f"{p}switch_tab0"},
        {"op": "close_tab", "index": 1, "wait_ms": 700, "marker": f"{p}close_tab1"},
    ])
    return steps


def dump_smaps(pid: int, out_path: Path) -> None:
    try:
        out_path.write_text(Path(f"/proc/{pid}/smaps").read_text(errors="replace"))
    except OSError:
        pass


def main() -> int:
    parser = argparse.ArgumentParser(description="Run scripted Loaf-FM navigation workload")
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--dataset", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--rust", action="store_true", help="Target Rust 0.5.1 QML URI")
    parser.add_argument("--cycles", type=int, default=1)
    parser.add_argument("--idle-s", type=int, default=20)
    parser.add_argument("--view-mode", choices=["grid", "list"], default="grid")
    parser.add_argument("--no-100k", action="store_true")
    parser.add_argument("--extra-cols", type=str, default="", help="Comma-separated extra columns to enable")
    parser.add_argument("--backend", choices=["offscreen", "wayland"], default="offscreen")
    parser.add_argument("--include-thumbnailers", action="store_true")
    parser.add_argument("--keep-cache", action="store_true", help="Reuse existing XDG_CACHE_HOME in --env-dir")
    parser.add_argument("--env-dir", type=Path, default=None)
    parser.add_argument("--steps-json", type=Path, default=None, help="Custom steps JSON file (overrides standard cycle)")
    parser.add_argument("--timeout-s", type=int, default=300)
    args = parser.parse_args()

    out_dir: Path = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    ds: Path = args.dataset.resolve()

    if args.env_dir:
        env_root = args.env_dir.resolve()
        env_root.mkdir(parents=True, exist_ok=True)
    else:
        env_root = Path(tempfile.mkdtemp(prefix="loaf-env-", dir="/tmp/loaf-cpu-memory-audit/env"))

    home_dir = env_root / "home"
    home_dir.mkdir(parents=True, exist_ok=True)
    empty_start = env_root / "start_empty"
    empty_start.mkdir(parents=True, exist_ok=True)
    if not args.keep_cache:
        shutil.rmtree(env_root / "cache", ignore_errors=True)
    (env_root / "config").mkdir(parents=True, exist_ok=True)
    (env_root / "data").mkdir(parents=True, exist_ok=True)
    (env_root / "cache").mkdir(parents=True, exist_ok=True)

    extra_cols = [c.strip() for c in args.extra_cols.split(",") if c.strip()]
    if args.steps_json:
        steps = json.loads(args.steps_json.read_text())
    else:
        steps = [{"op": "snapshot", "name": "startup", "wait_ms": 500, "marker": "snap_startup"}]
        for c in range(args.cycles):
            steps.extend(build_standard_cycle(ds, c, include_100k=not args.no_100k, extra_cols=extra_cols if c == 0 else None))
            steps.append({"op": "snapshot", "name": f"after_cycle_{c}", "wait_ms": 500, "marker": f"snap_after_cycle_{c}"})
        # Return to empty start dir and settle
        steps.append({"op": "nav", "path": str(empty_start), "wait_ms": 1000, "marker": "return_empty"})
        steps.append({"op": "wait", "wait_ms": args.idle_s * 1000, "marker": "idle_settle"})
        steps.append({"op": "snapshot", "name": "settled", "wait_ms": 500, "marker": "snap_settled"})

    main_url = "qrc:/qt/qml/app/loaf/qml/main.qml" if args.rust else "qrc:/qt/qml/Loaf/qml/main.qml"
    driver_qml_path = out_dir / "driver.qml"
    driver_qml_path.write_text(build_driver_qml(main_url, steps, view_mode=args.view_mode))

    env = os.environ.copy()
    env["HOME"] = str(home_dir)
    env["XDG_CONFIG_HOME"] = str(env_root / "config")
    env["XDG_DATA_HOME"] = str(env_root / "data")
    env["XDG_CACHE_HOME"] = str(env_root / "cache")
    env["QT_QUICK_CONTROLS_STYLE"] = "Basic"
    env["QT_FORCE_STDERR_LOGGING"] = "1"
    env["LOAF_QML"] = str(driver_qml_path)
    if args.backend == "offscreen":
        env["QT_QPA_PLATFORM"] = "offscreen"
        env.pop("WAYLAND_DISPLAY", None)
        env.pop("DISPLAY", None)
    if args.include_thumbnailers and env.get("AUDIT_THUMBNAILER_DATA_DIRS"):
        env["XDG_DATA_DIRS"] = f"{env['AUDIT_THUMBNAILER_DATA_DIRS']}:{env.get('XDG_DATA_DIRS', '')}"

    marker_file = out_dir / "marker.txt"
    marker_file.write_text("boot")
    log_path = out_dir / "app.log"

    proc = subprocess.Popen(
        [str(args.binary), "--new-window", str(empty_start)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        env=env,
        text=True,
        bufsize=1,
    )

    sampler_proc = subprocess.Popen(
        [
            sys.executable,
            str(Path(__file__).parent / "sampler.py"),
            "--pid", str(proc.pid),
            "--out", str(out_dir / "metrics.csv"),
            "--threads-out", str(out_dir / "threads.csv"),
            "--interval", "1.0",
            "--marker-file", str(marker_file),
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

    def _reader() -> None:
        with open(log_path, "w") as lf:
            assert proc.stdout is not None
            for line in proc.stdout:
                lf.write(line)
                lf.flush()
                m = re.search(r"AUDIT_MARKER\s+(\S+)", line)
                if m:
                    marker_file.write_text(m.group(1))
                s = re.search(r"AUDIT_SNAPSHOT\s+(\S+)", line)
                if s:
                    dump_smaps(proc.pid, out_dir / f"smaps_{s.group(1)}.txt")

    t = threading.Thread(target=_reader, daemon=True)
    t.start()

    try:
        rc = proc.wait(timeout=args.timeout_s)
    except subprocess.TimeoutExpired:
        proc.kill()
        rc = -9
    finally:
        t.join(timeout=3)
        sampler_proc.terminate()
        try:
            sampler_proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            sampler_proc.kill()

    print(f"[driver] Finished rc={rc}, metrics={out_dir / 'metrics.csv'}", flush=True)
    return 0 if rc == 0 else rc


if __name__ == "__main__":
    sys.exit(main())
