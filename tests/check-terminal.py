#!/usr/bin/env python3
"""Run after cargo build. Requires QtTest and QMLTermWidget 2.0."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

QML = r'''
TestCase { id: test; when: false }
Timer { interval: 350; running: true; onTriggered: {
    try {
        function check(ok, msg) { if (!ok) throw new Error(msg); }
        function until(predicate, msg) {
            for (let n = 0; n < 200 && !predicate(); n++) test.wait(25);
            check(predicate(), msg);
        }
        function snap(name) {
            test.wait(350);
            if (ARTIFACTS) test.grabImage(window.contentItem).save(ARTIFACTS + "/" + name + ".png");
        }
        window.width = 1160;
        window.height = 820;
        const left = ROOT + "/left", right = ROOT + "/right", weird = left + "/A '$; (echo nope)";
        pane0.engine.set_path(left);
        window.toggleSplit(right);
        const other = pane1Loader.item;
        window.setActivePane(pane0);
        until(() => other && !pane0.engine.loading && !other.engine.loading, "open split");
        test.keyClick(Qt.Key_F4);
        until(() => terminalLoader.item && terminalLoader.item.cwd === left, "F4 terminal");
        const panel = terminalLoader.item, shell = panel.session;
        check(panel.typing, "terminal did not take focus");
        test.keyClick(Qt.Key_L, Qt.ControlModifier);
        check(panel.typing && !window.isEditingPath, "path shortcut intercepted");
        // Shells without readline can retain Ctrl+L as literal input.
        // Clear the line before testing preservation of a separate command.
        shell.sendText("\u0015");
        shell.sendText("echo preserved");
        pane0.engine.set_path(weird);
        if (panel.canFollow) {
            until(() => shell.currentDir === weird, "special folder name");
            shell.sendText(" > result.txt\r");
            until(() => nativeBridge.fileExists(weird + "/result.txt"), "unfinished command");
        } else {
            test.wait(450);
            check(shell.currentDir === left, "unsupported shell changed unexpectedly");
            shell.sendText(" > result.txt\r");
            until(() => nativeBridge.fileExists(left + "/result.txt"), "fallback unfinished command");
        }
        shell.sendText("cd " + left + "/sub\r");
        until(() => pane0.engine.current_path === left + "/sub", "terminal to pane");
        window.toast("info", "Test notification");
        snap("terminal");
        check(toastItem.y + toastItem.height <= terminalLoader.mapToItem(window.contentItem, 0, 0).y,
              "notification covers terminal");
        shell.sendText("sleep 1\r");
        until(() => shell.hasActiveProcess, "foreground process");
        window.setActivePane(other);
        test.wait(450);
        check(shell.currentDir === left + "/sub", "changed folder during command");
        if (panel.canFollow)
            until(() => panel.cwd === right, "follow active pane after command");
        else
            until(() => !shell.hasActiveProcess, "command finished");
        test.keyClick(Qt.Key_F4);
        check(!terminalLoader.open && !panel.typing, "hide");
        test.keyClick(Qt.Key_F4);
        check(panel === terminalLoader.item && panel.typing, "resume");
        shell.sendText("exit\r");
        until(() => !terminalLoader.active, "session exit");
        console.log("TERMINAL_PASS");
    } catch (e) { console.error("TERMINAL_FAILURE", e, e.stack); }
    Qt.quit();
} }
'''

root = Path(__file__).resolve().parents[1]
shells = []
default_shell = os.environ.get("SHELL")
if default_shell and Path(default_shell).is_file():
    shells.append(default_shell)
for name in ("fish", "bash", "zsh", "sh"):
    found = shutil.which(name)
    if found and found not in shells:
        shells.append(found)
for shell_path in shells:
    with tempfile.TemporaryDirectory() as tmp:
        sandbox = Path(tmp)
        home = sandbox / "home"
        home.mkdir()
        left, right = sandbox / "left", sandbox / "right"
        for folder in (left, right):
            (folder / "sub").mkdir(parents=True)
        weird = left / "A '$; (echo nope)"
        weird.mkdir()
        for item in (root / "qml").iterdir():
            if item.name != "main.qml":
                (sandbox / item.name).symlink_to(item)
        source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
        source = source.replace('source: "TerminalPanel.qml"', 'source: "qrc:/qt/qml/app/loaf/qml/TerminalPanel.qml"')
        harness = QML.replace("ROOT", json.dumps(tmp)).replace("ARTIFACTS", json.dumps(os.getenv("LOAF_TEST_IMAGES", "")))
        (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + harness + "}\n")
        env = dict(os.environ, HOME=str(home), SHELL=shell_path, LOAF_QML=str(sandbox / "main.qml"),
                   QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software", QT_FORCE_STDERR_LOGGING="1")
        env.pop("ZDOTDIR", None)
        for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            (sandbox / key).mkdir()
            env[key] = str(sandbox / key)
        result = subprocess.run([str(root / "target/debug/loaf"), "--new-window", str(left)],
                                env=env, capture_output=True, text=True, timeout=30)
        output = result.stdout + result.stderr
        print(f"=== {shell_path} ===\n{output}")
        assert result.returncode == 0 and "TERMINAL_PASS" in output
        assert not any(msg in output for msg in ("Binding loop", "ReferenceError:", "TypeError:", "Unable to assign"))
        expected_dir = weird if Path(shell_path).name in ("fish", "bash", "zsh") else left
        assert (expected_dir / "result.txt").read_text() == "preserved\n"
