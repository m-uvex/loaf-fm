#!/usr/bin/env python3
"""Phase 1: Per-action strace recursion audit for Loaf-FM.

Uses exact AUDIT_ACTION_START / AUDIT_ACTION_END write() markers inside the
strace stream to attribute every syscall strictly to the isolated user action.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def make_action_qml(setup_steps: list[dict], action_steps: list[dict], main_url: str = "qrc:/qt/qml/Loaf/qml/main.qml") -> str:
    all_steps = (
        setup_steps
        + [{"op": "marker", "text": "AUDIT_ACTION_START", "wait_ms": 50}]
        + action_steps
        + [{"op": "marker", "text": "AUDIT_ACTION_END", "wait_ms": 200}]
    )
    steps_json = json.dumps(all_steps)
    return f"""import QtQuick

QtObject {{
    id: root
    property var win: null
    property var steps: {steps_json}
    property int idx: 0
    property int scrollTick: 0
    property int scrollMax: 0

    Component.onCompleted: {{
        var comp = Qt.createComponent("{main_url}");
        win = comp.createObject(null);
        win.width = 1280;
        win.height = 820;
        boot.start();
    }}

    property Timer boot: Timer {{
        interval: 1200
        repeat: false
        onTriggered: next()
    }}

    property Timer stepTimer: Timer {{
        interval: 300
        repeat: false
        onTriggered: next()
    }}

    property Timer scrollTimer: Timer {{
        interval: 120
        repeat: true
        onTriggered: {{
            var pane = win ? win.activePane : null;
            var view = pane ? (pane.gridView || pane.listView) : null;
            if (!view || scrollTick >= scrollMax) {{
                scrollTimer.stop();
                stepTimer.interval = 800;
                stepTimer.start();
                return;
            }}
            var maxY = Math.max(0, view.contentHeight - view.height);
            view.contentY = Math.round(maxY * (scrollTick / Math.max(1, scrollMax - 1)));
            scrollTick++;
        }}
    }}

    function next() {{
        if (idx >= steps.length) {{
            Qt.quit();
            return;
        }}
        var s = steps[idx++];
        var pane = win ? win.activePane : null;
        var eng = pane ? pane.engine : null;
        if (s.op === "marker") {{
            console.log(s.text);
        }} else if (s.op === "nav" && eng) {{
            eng.set_path(s.path);
        }} else if (s.op === "back" && eng) {{
            eng.go_back();
        }} else if (s.op === "forward" && eng) {{
            eng.go_forward();
        }} else if (s.op === "select_path" && pane && eng) {{
            var r = eng.row_of(s.path);
            if (r >= 0) pane.selectRow(r, false, false);
        }} else if (s.op === "open_path" && pane && eng) {{
            var r2 = eng.row_of(s.path);
            if (r2 >= 0) pane.openRow(r2);
        }} else if (s.op === "scroll") {{
            scrollTick = 0;
            scrollMax = s.ticks || 8;
            scrollTimer.start();
            return;
        }} else if (s.op === "new_tab" && win && win.newTab) {{
            win.newTab(s.path);
        }} else if (s.op === "switch_tab" && win && win.switchTab) {{
            win.switchTab(s.index || 0);
        }} else if (s.op === "properties" && win && win.showProperties) {{
            win.showProperties([s.path]);
        }} else if (s.op === "quick_look" && win && win.openQuickLook) {{
            win.openQuickLook(s.path);
        }}
        stepTimer.interval = s.wait_ms || 1200;
        stepTimer.start();
    }}
}}
"""


def parse_action_window(strace_path: Path, base_dir: str) -> dict:
    lines = strace_path.read_text(errors="replace").splitlines()
    in_window = False
    window_lines: list[str] = []
    for line in lines:
        if "AUDIT_ACTION_START" in line:
            in_window = True
            continue
        if "AUDIT_ACTION_END" in line:
            in_window = False
            break
        if in_window:
            window_lines.append(line)

    base_dir = base_dir.rstrip("/")
    base_parts = len(Path(base_dir).parts) if base_dir else 0

    dirs_opened: set[str] = set()
    beyond_dirs: set[str] = set()
    stat_total = 0
    stat_in_tree = 0
    stat_beyond_depth1 = 0
    getdents = 0
    inotify_add: list[str] = []
    inotify_rm = 0
    execves: list[str] = []
    max_depth = 0
    bytes_read = 0
    mountinfo_opens = 0
    wall_start = None
    wall_end = None

    ts_re = re.compile(r"^\d+\s+(\d+):(\d+):(\d+\.\d+)\s+")

    for line in window_lines:
        mt = ts_re.match(line)
        if mt:
            sec = int(mt.group(1)) * 3600 + int(mt.group(2)) * 60 + float(mt.group(3))
            if wall_start is None:
                wall_start = sec
            wall_end = sec

        if "/proc/self/mountinfo" in line or "/proc/self/mounts" in line:
            if "openat(" in line:
                mountinfo_opens += 1

        if "getdents64(" in line:
            getdents += 1
        elif "inotify_add_watch(" in line:
            m = re.search(r'inotify_add_watch\([^,]+,\s*"([^"]+)"', line)
            if m:
                inotify_add.append(m.group(1))
        elif "inotify_rm_watch(" in line:
            inotify_rm += 1
        elif "execve(" in line and "= 0" in line:
            m = re.search(r'execve\("([^"]+)",\s*(\[[^\]]*\])', line)
            if m:
                execves.append(f"{Path(m.group(1)).name} {m.group(2)}")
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
            stat_total += 1
            m = re.search(r'"([^"]+)"', line)
            if m and base_dir and (m.group(1) == base_dir or m.group(1).startswith(base_dir + "/")):
                stat_in_tree += 1
                depth = len(Path(m.group(1)).parts) - base_parts
                if depth > 1:
                    stat_beyond_depth1 += 1
                    if depth > max_depth:
                        max_depth = depth
        elif re.search(r"\bread\(", line):
            m = re.search(r"\)\s*=\s*(\d+)\b", line)
            if m:
                bytes_read += int(m.group(1))

    return {
        "window_syscalls": len(window_lines),
        "window_s": round((wall_end - wall_start), 3) if (wall_start is not None and wall_end is not None) else 0.0,
        "dirs_opened_total": len(dirs_opened),
        "dirs_opened_beyond_displayed": len(beyond_dirs),
        "sample_beyond_dirs": sorted(beyond_dirs)[:8],
        "getdents64_calls": getdents,
        "stat_calls_total": stat_total,
        "stat_calls_in_tree": stat_in_tree,
        "stat_calls_beyond_depth1": stat_beyond_depth1,
        "max_depth_below_displayed": max_depth,
        "inotify_add_count": len(inotify_add),
        "inotify_add_paths": inotify_add,
        "inotify_rm_count": inotify_rm,
        "mountinfo_opens": mountinfo_opens,
        "execve_count": len(execves),
        "execves": execves[:20],
        "bytes_read_kb": round(bytes_read / 1024.0, 1),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--dataset", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--include-thumbnailers", action="store_true")
    args = parser.parse_args()

    out_dir: Path = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    ds: Path = args.dataset.resolve()

    # Define isolated actions: (name, base_dir_for_depth, setup_steps, action_steps)
    actions = [
        (
            "01_single_click_file",
            str(ds / "Desktop"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "select_path", "path": str(ds / "Desktop" / "note_000.md"), "wait_ms": 1500}],
        ),
        (
            "02_single_click_folder_1k",
            str(ds / "Desktop"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "select_path", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 2000}],
        ),
        (
            "03_single_click_folder_10k",
            str(ds / "Desktop"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "select_path", "path": str(ds / "Desktop" / "subtree_10k"), "wait_ms": 3500}],
        ),
        (
            "04_double_click_open_1k",
            str(ds / "Desktop" / "subtree_1k"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "open_path", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 2000}],
        ),
        (
            "05_double_click_open_10k",
            str(ds / "Desktop" / "subtree_10k"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "open_path", "path": str(ds / "Desktop" / "subtree_10k"), "wait_ms": 3500}],
        ),
        (
            "06_sidebar_open_pictures",
            str(ds / "Pictures"),
            [],
            [{"op": "nav", "path": str(ds / "Pictures"), "wait_ms": 3000}],
        ),
        (
            "07_sidebar_open_documents_104k_tree",
            str(ds / "Documents"),
            [],
            [{"op": "nav", "path": str(ds / "Documents"), "wait_ms": 5000}],
        ),
        (
            "08_back_forward",
            str(ds / "Desktop"),
            [
                {"op": "nav", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 1500},
                {"op": "nav", "path": str(ds / "Documents" / "symlink-loops"), "wait_ms": 1500},
            ],
            [
                {"op": "back", "wait_ms": 1500},
                {"op": "forward", "wait_ms": 1500},
            ],
        ),
        (
            "09_tab_switch",
            str(ds / "Documents" / "deep-tree"),
            [
                {"op": "nav", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 1500},
                {"op": "new_tab", "path": str(ds / "Documents" / "deep-tree"), "wait_ms": 1500},
            ],
            [
                {"op": "switch_tab", "index": 0, "wait_ms": 1200},
                {"op": "switch_tab", "index": 1, "wait_ms": 1200},
            ],
        ),
        (
            "10_scroll_pictures",
            str(ds / "Pictures"),
            [{"op": "nav", "path": str(ds / "Pictures"), "wait_ms": 2500}],
            [{"op": "scroll", "ticks": 10, "wait_ms": 1500}],
        ),
        (
            "11_properties_folder_1k",
            str(ds / "Desktop"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "properties", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 2500}],
        ),
        (
            "12_quick_look_folder_1k",
            str(ds / "Desktop"),
            [{"op": "nav", "path": str(ds / "Desktop"), "wait_ms": 2500}],
            [{"op": "quick_look", "path": str(ds / "Desktop" / "subtree_1k"), "wait_ms": 1500}],
        ),
        (
            "13_quick_look_archive",
            str(ds / "Downloads"),
            [{"op": "nav", "path": str(ds / "Downloads"), "wait_ms": 2000}],
            [{"op": "quick_look", "path": str(ds / "Downloads" / "bundle_01.zip"), "wait_ms": 2000}],
        ),
        (
            "14_open_symlink_loops",
            str(ds / "Documents" / "symlink-loops"),
            [],
            [{"op": "nav", "path": str(ds / "Documents" / "symlink-loops"), "wait_ms": 2000}],
        ),
        (
            "15_open_deep_12_levels",
            str(ds / "Documents" / "deep-tree"),
            [],
            [{"op": "nav", "path": str(ds / "Documents" / "deep-tree"), "wait_ms": 2000}],
        ),
        (
            "16_open_videos_with_thumbnailers",
            str(ds / "Videos"),
            [],
            [{"op": "nav", "path": str(ds / "Videos"), "wait_ms": 3500}],
        ),
        (
            "17_open_pdfs_with_thumbnailers",
            str(ds / "Documents" / "PDFs"),
            [],
            [{"op": "nav", "path": str(ds / "Documents" / "PDFs"), "wait_ms": 3500}],
        ),
    ]

    summary: dict[str, dict] = {}
    for name, base_dir, setup_steps, action_steps in actions:
        env_root = Path(tempfile.mkdtemp(prefix=f"p1-{name}-", dir="/tmp/loaf-cpu-memory-audit/env"))
        for sub in ("home", "config", "data", "cache", "empty"):
            (env_root / sub).mkdir(parents=True, exist_ok=True)
        qml_path = out_dir / f"{name}.qml"
        qml_path.write_text(make_action_qml(setup_steps, action_steps))
        trace_path = out_dir / f"{name}.strace"

        env = os.environ.copy()
        env["HOME"] = str(env_root / "home")
        env["XDG_CONFIG_HOME"] = str(env_root / "config")
        env["XDG_DATA_HOME"] = str(env_root / "data")
        env["XDG_CACHE_HOME"] = str(env_root / "cache")
        env["QT_QPA_PLATFORM"] = "offscreen"
        env["QT_QUICK_CONTROLS_STYLE"] = "Basic"
        env["QT_FORCE_STDERR_LOGGING"] = "1"
        env["LOAF_QML"] = str(qml_path)
        env.pop("WAYLAND_DISPLAY", None)
        env.pop("DISPLAY", None)
        if args.include_thumbnailers and env.get("AUDIT_THUMBNAILER_DATA_DIRS"):
            env["XDG_DATA_DIRS"] = f"{env['AUDIT_THUMBNAILER_DATA_DIRS']}:{env.get('XDG_DATA_DIRS', '')}"

        cmd = [
            "strace", "-f", "-tt", "-T", "-s", "160",
            "-e", "trace=file,desc,getdents64,inotify_add_watch,inotify_rm_watch,execve",
            "-o", str(trace_path),
            str(args.binary), "--new-window", str(env_root / "empty"),
        ]
        print(f"[phase1] Tracing {name}...", flush=True)
        try:
            subprocess.run(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=45)
        except subprocess.TimeoutExpired:
            print(f"[phase1] WARNING: {name} timed out", flush=True)

        stats = parse_action_window(trace_path, base_dir)
        summary[name] = stats
        print(
            f"  -> dirs_beyond={stats['dirs_opened_beyond_displayed']}, "
            f"getdents64={stats['getdents64_calls']}, "
            f"stat_beyond_d1={stats['stat_calls_beyond_depth1']}, "
            f"max_depth={stats['max_depth_below_displayed']}, "
            f"inotify(+{stats['inotify_add_count']}/-{stats['inotify_rm_count']}), "
            f"execve={stats['execve_count']}",
            flush=True,
        )
        shutil.rmtree(env_root, ignore_errors=True)

    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2))
    print(f"[phase1] Saved {out_dir / 'summary.json'}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
