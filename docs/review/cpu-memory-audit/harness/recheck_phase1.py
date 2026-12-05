#!/usr/bin/env python3
"""Clean isolated re-trace of Desktop click/Properties/QuickLook actions + fixed execve parsing."""
import json, os, re, shutil, subprocess, tempfile
from pathlib import Path

P1_DIR = Path("/tmp/loaf-cpu-memory-audit/results/p1_recursion")
DS = Path("/tmp/loaf-cpu-memory-audit/datasets")
BIN = Path("./build/production/loaf").resolve()


def make_wait_ready_qml(setup_path: str, action_js: str, post_wait_ms: int) -> str:
    return f"""import QtQuick
QtObject {{
    id: root
    property var win: null
    property bool fired: false
    Component.onCompleted: {{
        var comp = Qt.createComponent("qrc:/qt/qml/Loaf/qml/main.qml");
        win = comp.createObject(null);
        win.width = 1280; win.height = 820;
        boot.start();
    }}
    property Timer boot: Timer {{
        interval: 800; repeat: false
        onTriggered: {{
            win.activePane.engine.set_path({json.dumps(setup_path)});
            pollReady.start();
        }}
    }}
    property Timer pollReady: Timer {{
        interval: 250; repeat: true
        onTriggered: {{
            var eng = win.activePane.engine;
            if (!fired && !eng.loading && eng.directory_size_state === "ready") {{
                fired = true;
                pollReady.stop();
                settleBefore.start();
            }}
        }}
    }}
    property Timer settleBefore: Timer {{
        interval: 400; repeat: false
        onTriggered: {{
            console.log("AUDIT_ACTION_START");
            {action_js}
            finishTimer.start();
        }}
    }}
    property Timer finishTimer: Timer {{
        interval: {post_wait_ms}; repeat: false
        onTriggered: {{
            console.log("AUDIT_ACTION_END");
            quitTimer.start();
        }}
    }}
    property Timer quitTimer: Timer {{
        interval: 150; repeat: false
        onTriggered: Qt.quit()
    }}
}}
"""


def parse_trace(trace_path: Path, base_dir: str) -> dict:
    lines = trace_path.read_text(errors="replace").splitlines()
    in_win = False
    win_lines = []
    for line in lines:
        if "AUDIT_ACTION_START" in line:
            in_win = True
            continue
        if "AUDIT_ACTION_END" in line:
            in_win = False
            break
        if in_win:
            win_lines.append(line)

    base_dir = base_dir.rstrip("/")
    base_parts = len(Path(base_dir).parts) if base_dir else 0
    dirs_opened, beyond_dirs = set(), set()
    stat_total = stat_in_tree = stat_beyond_d1 = getdents = inotify_rm = max_depth = mountinfo_opens = 0
    bytes_read = 0
    inotify_add, execves = [], []
    wall_start = wall_end = None
    ts_re = re.compile(r"^\d+\s+(\d+):(\d+):(\d+\.\d+)\s+")

    for line in win_lines:
        mt = ts_re.match(line)
        if mt:
            sec = int(mt.group(1)) * 3600 + int(mt.group(2)) * 60 + float(mt.group(3))
            if wall_start is None:
                wall_start = sec
            wall_end = sec
        if ("/proc/self/mountinfo" in line or "/proc/self/mounts" in line) and "openat(" in line:
            mountinfo_opens += 1
        if "getdents64(" in line:
            getdents += 1
        elif "inotify_add_watch(" in line:
            m = re.search(r'inotify_add_watch\([^,]+,\s*"([^"]+)"', line)
            if m:
                inotify_add.append(m.group(1))
        elif "inotify_rm_watch(" in line:
            inotify_rm += 1
        elif "execve(" in line and "= -" not in line:
            m = re.search(r'execve\("([^"]+)",\s*(\[[^\]]*\])', line)
            if m:
                prog = Path(m.group(1)).name
                if not prog.startswith("."):  # skip Nix .*-wrapped second exec
                    execves.append(f"{prog} {m.group(2)[:120]}")
        elif "openat(" in line and "O_DIRECTORY" in line and "= -" not in line:
            m = re.search(r'openat\([^,]+,\s*"([^"]+)"', line)
            if m:
                p = m.group(1)
                dirs_opened.add(p)
                if base_dir and p.startswith(base_dir + "/"):
                    depth = len(Path(p).parts) - base_parts
                    max_depth = max(max_depth, depth)
                    beyond_dirs.add(p)
        elif re.search(r"\b(newfstatat|statx|lstat|stat)\(", line):
            stat_total += 1
            m = re.search(r'"([^"]+)"', line)
            if m and base_dir and (m.group(1) == base_dir or m.group(1).startswith(base_dir + "/")):
                stat_in_tree += 1
                depth = len(Path(m.group(1)).parts) - base_parts
                if depth > 1:
                    stat_beyond_d1 += 1
                    max_depth = max(max_depth, depth)
        elif re.search(r"\bread\(", line):
            m = re.search(r"\)\s*=\s*(\d+)\b", line)
            if m:
                bytes_read += int(m.group(1))

    return {
        "window_syscalls": len(win_lines),
        "window_s": round(wall_end - wall_start, 3) if wall_start is not None and wall_end is not None else 0.0,
        "dirs_opened_total": len(dirs_opened),
        "dirs_opened_beyond_displayed": len(beyond_dirs),
        "sample_beyond_dirs": sorted(beyond_dirs)[:6],
        "getdents64_calls": getdents,
        "stat_calls_total": stat_total,
        "stat_calls_in_tree": stat_in_tree,
        "stat_calls_beyond_depth1": stat_beyond_d1,
        "max_depth_below_displayed": max_depth,
        "inotify_add_count": len(inotify_add),
        "inotify_add_paths": inotify_add,
        "inotify_rm_count": inotify_rm,
        "mountinfo_opens": mountinfo_opens,
        "execve_count": len(execves),
        "execves": execves[:15],
        "bytes_read_kb": round(bytes_read / 1024.0, 1),
    }


retraces = [
    ("01_single_click_file", str(DS / "Desktop"),
     f'var r = win.activePane.engine.row_of({json.dumps(str(DS / "Desktop" / "note_000.md"))}); if (r >= 0) win.activePane.selectRow(r, false, false);', 1200),
    ("02_single_click_folder_1k", str(DS / "Desktop"),
     f'var r = win.activePane.engine.row_of({json.dumps(str(DS / "Desktop" / "subtree_1k"))}); if (r >= 0) win.activePane.selectRow(r, false, false);', 2500),
    ("03_single_click_folder_10k", str(DS / "Desktop"),
     f'var r = win.activePane.engine.row_of({json.dumps(str(DS / "Desktop" / "subtree_10k"))}); if (r >= 0) win.activePane.selectRow(r, false, false);', 5000),
    ("11_properties_folder_1k", str(DS / "Desktop"),
     f'win.showProperties([{json.dumps(str(DS / "Desktop" / "subtree_1k"))}]);', 2500),
    ("12_quick_look_folder_1k", str(DS / "Desktop"),
     f'win.openQuickLook({json.dumps(str(DS / "Desktop" / "subtree_1k"))});', 1500),
]

for name, setup_path, js, wait_ms in retraces:
    env_root = Path(tempfile.mkdtemp(prefix=f"p1r-{name}-", dir="/tmp/loaf-cpu-memory-audit/env"))
    for sub in ("home", "config", "data", "cache", "empty"):
        (env_root / sub).mkdir(parents=True, exist_ok=True)
    qml_path = P1_DIR / f"{name}.qml"
    qml_path.write_text(make_wait_ready_qml(setup_path, js, wait_ms))
    trace_path = P1_DIR / f"{name}.strace"
    env = os.environ.copy()
    env.update(HOME=str(env_root/"home"), XDG_CONFIG_HOME=str(env_root/"config"),
               XDG_DATA_HOME=str(env_root/"data"), XDG_CACHE_HOME=str(env_root/"cache"),
               QT_QPA_PLATFORM="offscreen", QT_QUICK_CONTROLS_STYLE="Basic",
               QT_FORCE_STDERR_LOGGING="1", LOAF_QML=str(qml_path))
    env.pop("WAYLAND_DISPLAY", None); env.pop("DISPLAY", None)
    subprocess.run([
        "strace", "-f", "-tt", "-T", "-s", "160",
        "-e", "trace=file,desc,getdents64,inotify_add_watch,inotify_rm_watch,execve",
        "-o", str(trace_path), str(BIN), "--new-window", str(env_root / "empty"),
    ], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=45)
    shutil.rmtree(env_root, ignore_errors=True)

base_dirs = {
    "01_single_click_file": str(DS / "Desktop"),
    "02_single_click_folder_1k": str(DS / "Desktop"),
    "03_single_click_folder_10k": str(DS / "Desktop"),
    "04_double_click_open_1k": str(DS / "Desktop" / "subtree_1k"),
    "05_double_click_open_10k": str(DS / "Desktop" / "subtree_10k"),
    "06_sidebar_open_pictures": str(DS / "Pictures"),
    "07_sidebar_open_documents_104k_tree": str(DS / "Documents"),
    "08_back_forward": str(DS / "Desktop"),
    "09_tab_switch": str(DS / "Documents" / "deep-tree"),
    "10_scroll_pictures": str(DS / "Pictures"),
    "11_properties_folder_1k": str(DS / "Desktop"),
    "12_quick_look_folder_1k": str(DS / "Desktop"),
    "13_quick_look_archive": str(DS / "Downloads"),
    "14_open_symlink_loops": str(DS / "Documents" / "symlink-loops"),
    "15_open_deep_12_levels": str(DS / "Documents" / "deep-tree"),
    "16_open_videos_with_thumbnailers": str(DS / "Videos"),
    "17_open_pdfs_with_thumbnailers": str(DS / "Documents" / "PDFs"),
}

summary = {}
for name, bdir in base_dirs.items():
    st = parse_trace(P1_DIR / f"{name}.strace", bdir)
    summary[name] = st
    print(f"{name:36s} dirs_beyond={st['dirs_opened_beyond_displayed']:4d} getdents={st['getdents64_calls']:4d} stat_d>1={st['stat_calls_beyond_depth1']:6d} depth={st['max_depth_below_displayed']:2d} inotify=+{st['inotify_add_count']}/-{st['inotify_rm_count']} execve={st['execve_count']:2d} ({', '.join(e.split()[0] for e in st['execves'][:4])})")

(P1_DIR / "summary_clean.json").write_text(json.dumps(summary, indent=2))
