#!/usr/bin/env python3
"""Trace Rust 0.5.1 on key recursion actions for exact side-by-side Phase 4 comparison."""
import json, os, re, shutil, subprocess, tempfile
from pathlib import Path

RUST_BIN = Path("/nix/store/0mhpmrwrhrj2ia0xxkjbggs9yvi8ajiv-loaf-0.5.1/bin/loaf")
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
OUT = Path("/tmp/loaf-cpu-memory-audit/results/p4_rust_strace")
OUT.mkdir(parents=True, exist_ok=True)


def make_qml(setup_steps, action_steps):
    steps = setup_steps + [{"op": "marker", "text": "AUDIT_ACTION_START", "wait_ms": 50}] + action_steps + [{"op": "marker", "text": "AUDIT_ACTION_END", "wait_ms": 200}]
    return f"""import QtQuick
QtObject {{
    id: root
    property var win: null
    property var steps: {json.dumps(steps)}
    property int idx: 0
    Component.onCompleted: {{
        var comp = Qt.createComponent("qrc:/qt/qml/app/loaf/qml/main.qml");
        win = comp.createObject(null);
        win.width = 1280; win.height = 820;
        boot.start();
    }}
    property Timer boot: Timer {{ interval: 1000; repeat: false; onTriggered: next() }}
    property Timer st: Timer {{ interval: 300; repeat: false; onTriggered: next() }}
    function next() {{
        if (idx >= steps.length) {{ Qt.quit(); return; }}
        var s = steps[idx++];
        var pane = win ? win.activePane : null;
        var eng = pane ? pane.engine : null;
        if (s.op === "marker") console.log(s.text);
        else if (s.op === "nav" && eng) eng.set_path(s.path);
        else if (s.op === "select_path" && pane && eng) {{ var r = eng.row_of(s.path); if (r >= 0) pane.selectRow(r, false, false); }}
        else if (s.op === "open_path" && pane && eng) {{ var r2 = eng.row_of(s.path); if (r2 >= 0) pane.openRow(r2); }}
        st.interval = s.wait_ms || 2000;
        st.start();
    }}
}}
"""


def parse(trace_path: Path, base_dir: str) -> dict:
    in_win = False
    win_lines = []
    for line in trace_path.read_text(errors="replace").splitlines():
        if "AUDIT_ACTION_START" in line:
            in_win = True; continue
        if "AUDIT_ACTION_END" in line:
            break
        if in_win:
            win_lines.append(line)
    base_dir = base_dir.rstrip("/")
    base_parts = len(Path(base_dir).parts)
    beyond_dirs = set()
    getdents = stat_d1 = max_depth = inotify_add = inotify_rm = execve = 0
    for line in win_lines:
        if "getdents64(" in line: getdents += 1
        elif "inotify_add_watch(" in line: inotify_add += 1
        elif "inotify_rm_watch(" in line: inotify_rm += 1
        elif "execve(" in line and "= -" not in line:
            m = re.search(r'execve\("([^"]+)"', line)
            if m and not Path(m.group(1)).name.startswith("."): execve += 1
        elif "openat(" in line and "O_DIRECTORY" in line and "= -" not in line:
            m = re.search(r'openat\([^,]+,\s*"([^"]+)"', line)
            if m and m.group(1).startswith(base_dir + "/"):
                beyond_dirs.add(m.group(1))
                max_depth = max(max_depth, len(Path(m.group(1)).parts) - base_parts)
        elif re.search(r"\b(newfstatat|statx|lstat|stat)\(", line):
            m = re.search(r'"([^"]+)"', line)
            if m and m.group(1).startswith(base_dir + "/"):
                d = len(Path(m.group(1)).parts) - base_parts
                if d > 1:
                    stat_d1 += 1
                    max_depth = max(max_depth, d)
    return {
        "dirs_beyond": len(beyond_dirs),
        "getdents64": getdents,
        "stat_beyond_d1": stat_d1,
        "max_depth": max_depth,
        "inotify_add": inotify_add,
        "inotify_rm": inotify_rm,
        "execve": execve,
    }


tests = [
    ("02_single_click_folder_1k", str(DS / "Desktop"), [{"op": "nav", "path": str(DS / "Desktop"), "wait_ms": 5000}], [{"op": "select_path", "path": str(DS / "Desktop" / "subtree_1k"), "wait_ms": 2500}]),
    ("04_double_click_open_1k", str(DS / "Desktop" / "subtree_1k"), [{"op": "nav", "path": str(DS / "Desktop"), "wait_ms": 5000}], [{"op": "open_path", "path": str(DS / "Desktop" / "subtree_1k"), "wait_ms": 2500}]),
    ("07_open_documents_104k", str(DS / "Documents"), [], [{"op": "nav", "path": str(DS / "Documents"), "wait_ms": 5000}]),
]

res = {}
for name, bdir, setup, act in tests:
    er = Path(tempfile.mkdtemp(prefix=f"p4-{name}-", dir="/tmp/loaf-cpu-memory-audit/env"))
    for sub in ("home", "config", "data", "cache", "empty"): (er / sub).mkdir(parents=True, exist_ok=True)
    qp = OUT / f"{name}.qml"; qp.write_text(make_qml(setup, act))
    tp = OUT / f"{name}.strace"
    env = os.environ.copy()
    env.update(HOME=str(er/"home"), XDG_CONFIG_HOME=str(er/"config"), XDG_DATA_HOME=str(er/"data"), XDG_CACHE_HOME=str(er/"cache"),
               QT_QPA_PLATFORM="offscreen", QT_QUICK_CONTROLS_STYLE="Basic", QT_FORCE_STDERR_LOGGING="1", LOAF_QML=str(qp))
    env.pop("WAYLAND_DISPLAY", None); env.pop("DISPLAY", None)
    subprocess.run(["strace", "-f", "-tt", "-T", "-s", "160", "-e", "trace=file,desc,getdents64,inotify_add_watch,inotify_rm_watch,execve",
                    "-o", str(tp), str(RUST_BIN), "--new-window", str(er / "empty")], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=45)
    res[name] = parse(tp, bdir)
    print(f"[rust strace] {name:30s} {res[name]}", flush=True)
    shutil.rmtree(er, ignore_errors=True)
(OUT / "summary.json").write_text(json.dumps(res, indent=2))
