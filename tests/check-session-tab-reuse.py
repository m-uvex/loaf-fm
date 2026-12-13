#!/usr/bin/env python3
"""Verify saved tabs survive path-based opens and existing tabs are reused.

Build first with cargo build. Requires QtTest QML.
"""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


QML_RESTORE_AND_REUSE = r"""
TestCase { id: sessionTabTest; when: false }
Timer {
    interval: 200
    running: true
    onTriggered: {
        try {
            function check(ok, message) { if (!ok) throw new Error(message); }

            // Cold start with __DIR_B__ (already tab 1 in saved session) keeps all 3 tabs and focuses tab 1.
            check(window.tabs.length === 3, "Expected 3 restored tabs, got " + window.tabs.length);
            check(window.currentTab === 1, "Expected pre-open tab 1 focused, got " + window.currentTab);
            check(window.engine.current_path === __DIR_B__, "Expected active path B, got " + window.engine.current_path);

            // Warm open for already-open __DIR_A__ (with trailing slash) focuses tab 0 without duplicating.
            window.handleOpenRequest([__DIR_A__ + "/"], "tab");
            sessionTabTest.wait(80);
            check(window.tabs.length === 3, "Trailing-slash reuse kept 3 tabs, got " + window.tabs.length);
            check(window.currentTab === 0, "Focused existing tab 0, got " + window.currentTab);

            // Warm open for unvisited __DIR_D__ opens a new tab alongside the restored ones.
            window.handleOpenRequest([__DIR_D__], "tab");
            sessionTabTest.wait(80);
            check(window.tabs.length === 4, "New path opened 4th tab, got " + window.tabs.length);
            check(window.engine.current_path === __DIR_D__, "Active path D, got " + window.engine.current_path);

            // Warm window open opens HOME once alongside existing tabs, then reuses that tab.
            window.handleOpenRequest([], "window");
            sessionTabTest.wait(80);
            check(window.tabs.length === 5, "First window request added HOME tab, got " + window.tabs.length);
            var homeTab = window.currentTab;
            window.handleOpenRequest([__DIR_A__], "tab");
            sessionTabTest.wait(60);
            window.handleOpenRequest([], "window");
            sessionTabTest.wait(60);
            check(window.tabs.length === 5 && window.currentTab === homeTab,
                "Second window request reused HOME tab " + homeTab + ", got len=" + window.tabs.length + " cur=" + window.currentTab);

            console.log("SESSION_TAB_REUSE_PASS");
            window.close();
            Qt.quit();
        } catch (error) {
            console.error("SESSION_TAB_REUSE_FAILURE", error);
            Qt.quit();
        }
    }
}
"""

QML_EXPLICIT_NEW_WINDOW = r"""
TestCase { id: newWinTest; when: false }
Timer {
    interval: 200
    running: true
    onTriggered: {
        try {
            function check(ok, message) { if (!ok) throw new Error(message); }
            check(window.tabs.length === 1, "Explicit --new-window with path opens 1 tab, got " + window.tabs.length);
            check(window.engine.current_path === __DIR_D__, "Explicit --new-window path mismatch, got " + window.engine.current_path);
            console.log("EXPLICIT_NEW_WINDOW_PASS");
            window.close();
            Qt.quit();
        } catch (error) {
            console.error("EXPLICIT_NEW_WINDOW_FAILURE", error);
            Qt.quit();
        }
    }
}
"""


def run_case(binary: Path, root: Path, qml_snippet: str, cli_args: list[str], extra_dirs: dict[str, str], config_path: Path, env_base: dict[str, str]) -> str:
    with tempfile.TemporaryDirectory(prefix="loaf-qml-sandbox-") as qml_tmp:
        sandbox = Path(qml_tmp)
        for entry in (root / "qml").iterdir():
            if entry.name != "main.qml":
                (sandbox / entry.name).symlink_to(entry)
        source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
        snippet = qml_snippet
        for key, val in extra_dirs.items():
            snippet = snippet.replace(key, json.dumps(val))
        (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + snippet + "}\n")
        env = env_base.copy()
        env["LOAF_QML"] = str(sandbox / "main.qml")
        cmd = [str(binary), *cli_args]
        if "--new-window" not in cli_args and shutil.which("dbus-run-session"):
            cmd = ["dbus-run-session", "--", *cmd]
        log_path = sandbox / "run.log"
        with open(log_path, "wb") as log_file:
            try:
                result = subprocess.run(cmd, env=env, stdout=log_file, stderr=subprocess.STDOUT, timeout=30)
            except subprocess.TimeoutExpired:
                print("TIMED OUT LOG:", log_path.read_text(errors="replace"))
                raise
        output = log_path.read_text(errors="replace")
        assert result.returncode == 0, output
        assert not any(err in output for err in ("FAILURE", "Binding loop detected", "ReferenceError:", "TypeError:")), output
        assert config_path.exists(), "Config missing after close"
        return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    binary = (args.binary or root / "target/debug/loaf").resolve()

    with tempfile.TemporaryDirectory(prefix="loaf-session-reuse-") as directory:
        sandbox = Path(directory)
        dirs = {}
        for name in ("A", "B", "C", "D"):
            d = sandbox / f"dir_{name}"
            d.mkdir()
            dirs[f"__DIR_{name}__"] = str(d)

        env = os.environ.copy()
        env.pop("QT_LOGGING_RULES", None)
        env.update(
            QT_QPA_PLATFORM="offscreen",
            QT_QUICK_BACKEND="software",
            QT_QUICK_CONTROLS_STYLE="Basic",
            QT_FORCE_STDERR_LOGGING="1",
        )
        for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            p = sandbox / key
            p.mkdir()
            env[key] = str(p)

        cfg_dir = sandbox / "XDG_CONFIG_HOME/loaf"
        cfg_dir.mkdir(parents=True)
        cfg_path = cfg_dir / "config.json"
        saved_session = {
            "tabs": [
                {"states": [json.dumps({"location": dirs["__DIR_A__"], "back": [], "forward": []}), ""], "split": False, "active": 0},
                {"states": [json.dumps({"location": dirs["__DIR_B__"], "back": [], "forward": []}), ""], "split": False, "active": 0},
                {"states": [json.dumps({"location": dirs["__DIR_C__"], "back": [], "forward": []}), ""], "split": False, "active": 0},
            ],
            "current": 0,
            "width": 1000,
            "height": 700,
            "maximized": False,
            "sidebar": True,
        }
        cfg_path.write_text(json.dumps({"openInNewWindow": "false", "session": json.dumps(saved_session)}))

        # 1. Explicit --new-window with a path opens 1 tab and must NOT clobber saved session on close.
        out1 = run_case(binary, root, QML_EXPLICIT_NEW_WINDOW, ["--new-window", dirs["__DIR_D__"]], dirs, cfg_path, env)
        assert "EXPLICIT_NEW_WINDOW_PASS" in out1, out1
        persisted_after_newwin = json.loads(json.loads(cfg_path.read_text())["session"])
        assert len(persisted_after_newwin["tabs"]) == 3, f"New window overwrote saved tabs: {persisted_after_newwin}"

        # 2. Normal launch with __DIR_B__ (without --new-window) restores all 3 saved tabs and reuses existing ones.
        out2 = run_case(binary, root, QML_RESTORE_AND_REUSE, [dirs["__DIR_B__"]], dirs, cfg_path, env)
        assert "SESSION_TAB_REUSE_PASS" in out2, out2
        persisted_after_normal = json.loads(json.loads(cfg_path.read_text())["session"])
        assert len(persisted_after_normal["tabs"]) == 5, f"Expected 5 persisted tabs, got {persisted_after_normal}"
        print("ALL_SESSION_TAB_REUSE_TESTS_PASS")


if __name__ == "__main__":
    main()
