#!/usr/bin/env python3
"""Run after cargo build. Requires QtTest and diffutils."""
import json
import os
from pathlib import Path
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
        paneTools.toggleLink();
        pane0.engine.set_path(left + "/sub");
        until(() => other.engine.current_path === right + "/sub", "linked forward");
        other.engine.navigate_up();
        until(() => pane0.engine.current_path === left && !pane0.engine.loading, "linked reverse");
        pane0.engine.set_path(weird);
        check(!paneTools.linked && other.engine.current_path === right, "missing counterpart");
        pane0.engine.set_path(left);
        until(() => !pane0.engine.loading, "restore left");
        paneTools.scan("compare");
        until(() => !paneTools.busy, "compare");
        check(paneTools.rows.some(row => row[0] === "left-only"), "left-only");
        snap("compare");
        paneTools.scan("duplicates");
        until(() => !paneTools.busy, "duplicates");
        check(paneTools.rows.length === 1, "one duplicate");
        snap("duplicates");
        pane0.selectPaths([left + "/note.txt"]);
        paneTools.compareFiles();
        until(() => !paneTools.busy, "diff");
        check(paneTools.rows.some(row => row[0] === "add" && row[3] === "after"), "diff content");
        snap("diff");
        test.keyClick(Qt.Key_Escape);
        until(() => !paneTools.dialogOpen, "close");
        window.defocusInputs();
        pane0.selectPaths([left + "/note.txt"]);
        test.keyClick(Qt.Key_F6);
        until(() => conflictDialog && conflictDialog.visible, "move conflict");
        conflictDialog.close();
        until(() => !window.anyModalOpen, "cancel conflict");
        check(nativeBridge.fileExists(left + "/note.txt"), "cancel removed source");
        pane0.selectPaths([left + "/copy.txt"]);
        window.defocusInputs();
        test.keyClick(Qt.Key_F5);
        until(() => nativeBridge.fileExists(right + "/copy.txt"), "F5 copy");
        check(nativeBridge.fileExists(left + "/copy.txt"), "source removed by copy");
        window.setActivePane(other);
        other.selectPaths([right + "/move.txt"]);
        test.keyClick(Qt.Key_F6);
        until(() => nativeBridge.fileExists(left + "/move.txt") && !nativeBridge.fileExists(right + "/move.txt"), "F6 move");
        window.setActivePane(pane0);
        window.toggleSplit();
        paneTools.scan("duplicates");
        until(() => !paneTools.busy && paneTools.dialogOpen, "single pane duplicates");
        paneTools.reveal(left + "/sub/twin.txt", pane0);
        until(() => pane0.selectedPaths().includes(left + "/sub/twin.txt"), "reveal match");
        window.toggleSplit(right);
        const second = pane1Loader.item;
        until(() => second && !second.engine.loading && !pane0.engine.loading, "reopen split");
        window.setActivePane(second);
        window.defocusInputs();
        test.wait(600);
        test.keyClick(Qt.Key_F3);
        until(() => !window.splitView && pane0.engine.current_path === right, "F3 keeps focused pane");
        const settled = () => pane1Loader.item && !pane1Loader.item.engine.loading && !pane0.engine.loading;
        // The right pane was kept, so the next split opens on the left.
        until(() => pane1Loader.item === null, "unload after close");
        window.toggleSplit();
        until(settled, "reopen on the left");
        check(window.activePane === pane0, "new pane not on the left");
        check(pane0.engine.current_path === right && pane1Loader.item.engine.current_path === right, "folder lost on reopen");
        // Keeping the right pane again, then opening somewhere else.
        window.setActivePane(pane1Loader.item);
        window.toggleSplit();
        until(() => pane1Loader.item === null && !pane0.engine.loading, "unload after second close");
        window.toggleSplit(left);
        until(settled, "reopen with a folder");
        check(pane0.engine.current_path === left && pane1Loader.item.engine.current_path === right, "wrong sides");
        // Keeping the left pane puts the next one back on the right.
        window.toggleSplit();
        until(() => pane1Loader.item === null && !pane0.engine.loading, "unload after keeping left");
        window.toggleSplit(right);
        until(settled, "reopen on the right");
        check(window.activePane === pane1Loader.item && pane0.engine.current_path === left, "new pane not on the right");
        console.log("PANE_TOOLS_PASS");
    } catch (e) { console.error("PANE_TOOLS_FAILURE", e, e.stack); }
    Qt.quit();
} }
'''

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as tmp:
    sandbox = Path(tmp)
    left, right = sandbox / "left", sandbox / "right"
    for folder in (left, right):
        (folder / "sub").mkdir(parents=True)
        (folder / "sub/twin.txt").write_text("match")
    weird = left / "A '$; (echo nope)"
    weird.mkdir()
    (left / "note.txt").write_text("before\n")
    (right / "note.txt").write_text("after\n")
    (left / "copy.txt").write_text("copy")
    (right / "move.txt").write_text("move")
    for item in (root / "qml").iterdir():
        if item.name != "main.qml":
            (sandbox / item.name).symlink_to(item)
    source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
    harness = QML.replace("ROOT", json.dumps(tmp)).replace("ARTIFACTS", json.dumps(os.getenv("LOAF_TEST_IMAGES", "")))
    (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + harness + "}\n")
    env = dict(os.environ, LOAF_QML=str(sandbox / "main.qml"), QT_QPA_PLATFORM="offscreen",
               QT_QUICK_BACKEND="software", QT_FORCE_STDERR_LOGGING="1")
    for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
        (sandbox / key).mkdir()
        env[key] = str(sandbox / key)
    result = subprocess.run([str(root / "target/debug/loaf"), "--new-window", str(left)],
                            env=env, capture_output=True, text=True, timeout=30)
    output = result.stdout + result.stderr
    print(output)
    assert result.returncode == 0 and "PANE_TOOLS_PASS" in output
    assert not any(msg in output for msg in ("Binding loop", "ReferenceError:", "TypeError:", "Unable to assign"))
    assert (right / "note.txt").read_text() == "after\n"
    assert (right / "copy.txt").read_text() == "copy"
    assert (left / "move.txt").read_text() == "move"
