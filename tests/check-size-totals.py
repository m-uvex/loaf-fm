#!/usr/bin/env python3
"""Portable UI regression test for pane directory and selection size badges.

Exercises genuine QtTest mouse clicks against an isolated temporary fixture.
"""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]

QML_COMMON = r"""
TestCase {
    id: updateTest
    when: false
}

function uCheck(condition, message) {
    if (!condition)
        throw new Error(message || "Check failed");
}

function uWait(predicate, message, timeoutMs) {
    var deadline = Date.now() + (timeoutMs || 5000);
    while (Date.now() < deadline) {
        if (predicate())
            return;
        updateTest.wait(30);
    }
    throw new Error(message || "Timed out");
}

function uFind(root, predicate) {
    if (!root)
        return null;
    if (predicate(root))
        return root;
    var children = root.children || [];
    for (var i = 0; i < children.length; i++) {
        var hit = uFind(children[i], predicate);
        if (hit)
            return hit;
    }
    return null;
}

function uFindAll(root, predicate, out) {
    out = out || [];
    if (!root)
        return out;
    if (predicate(root))
        out.push(root);
    var children = root.children || [];
    for (var i = 0; i < children.length; i++)
        uFindAll(children[i], predicate, out);
    return out;
}

function uHasText(root, needle) {
    return uFind(root, function(n) {
        return typeof n.text === "string" && n.text.indexOf(needle) >= 0;
    }) !== null;
}
"""

QML = QML_COMMON + r"""
function sizeWait(p, count, text) {
    try {
        uWait(function() {
            return !p.engine.loading && p.engine.item_count === count
                && p.engine.directory_size_state === "ready" && p.engine.directory_size_text === text;
        }, "Directory total did not settle");
    } catch (error) {
        throw new Error("Expected " + count + " / " + text + "; got " + p.engine.item_count
            + " / " + p.engine.directory_size_text + " / " + p.engine.directory_size_state
            + "; hidden=" + p.engine.show_hidden + "; filter=" + p.engine.filter_text);
    }
}
function selectWait(p, count, text) {
    uWait(function() {
        return p.selectedCount === count && p.engine.selection_size_state === "ready"
            && p.engine.selection_size_text === text;
    }, "Selection total: count=" + p.selectedCount + " text=" + p.engine.selection_size_text);
}
function clickSizePath(p, path, modifiers) {
    var row = p.engine.row_of(path);
    uCheck(row >= 0, "Missing fixture row " + path);
    p.ensureVisible(row);
    updateTest.wait(40);
    var item = p.isList() ? p.listView.itemAtIndex(row) : uFind(
        (p.isGroupedGrid() ? p.groupedListView : p.gridView).contentItem,
        function(n) { return n.itemPath === path; });
    uCheck(item, "Missing rendered fixture card");
    var point = item.mapToItem(p, Math.min(item.width / 2, 90), item.height / 2);
    updateTest.mouseClick(p, point.x, point.y, Qt.LeftButton, modifiers || Qt.NoModifier);
    updateTest.wait(30);
}
function checkSizeBadges(p) {
    var labels = uFindAll(p, function(n) {
        return typeof n.text === "string" && n.text.indexOf(" · ") >= 0
            && typeof n.truncated === "boolean";
    });
    uCheck(labels.length >= (p.selectedCount > 0 ? 2 : 1), "Missing size badges");
    for (var i = 0; i < labels.length; i++) {
        var label = labels[i];
        var at = label.parent.mapToItem(p, 0, 0);
        uCheck(at.x >= -1 && at.x + label.parent.width <= p.width + 1,
            "Size badge outside pane: " + at.x + ", width=" + label.parent.width + ", pane=" + p.width);
        uCheck(label.Accessible.name === label.text, "Full accessible badge text missing");
    }
}
Timer {
    interval: 180; running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            theme.lowPowerSetting = "on";
            window.width = 1080; window.height = 720;
            var p = pane0;
            p.engine.show_hidden = false;
            p.engine.set_group("none", true);
            p.engine.set_sort("name", true);
            if (p.isList()) p.engine.toggle_view_mode();
            uCheck(p.engine.set_path(sizeFixture.root), "Fixture navigation rejected");
            sizeWait(p, 4, "7.5 KB");
            var alpha = sizeFixture.root + "/alpha.bin";
            var beta = sizeFixture.root + "/beta.bin";
            var folder = sizeFixture.root + "/folder";
            clickSizePath(p, alpha); selectWait(p, 1, "1.0 KB");
            clickSizePath(p, beta, Qt.ControlModifier); selectWait(p, 2, "3.0 KB");
            clickSizePath(p, folder); selectWait(p, 1, "4.5 KB");
            clickSizePath(p, alpha, Qt.ControlModifier); selectWait(p, 2, "5.5 KB");
            sizeWait(p, 4, "7.5 KB");
            checkSizeBadges(p);
            console.log("SIZES_GRID_AND_FOLDER_PASS");

            p.clearSelection();
            p.engine.toggle_view_mode();
            uWait(function() { return p.isList() && p.listView; }, "List did not load");
            clickSizePath(p, alpha); selectWait(p, 1, "1.0 KB");
            clickSizePath(p, beta, Qt.ShiftModifier); selectWait(p, 2, "3.0 KB");
            checkSizeBadges(p);
            console.log("SIZES_LIST_SHIFT_PASS");

            p.clearSelection();
            if (p.isList()) p.engine.toggle_view_mode();
            if (p.isBookshelf()) p.engine.toggle_view_mode();
            p.engine.set_group("name", true);
            uWait(function() { return p.isGroupedGrid() && p.groupedListView && p.groupedListView.contentItem; },
                "Grouped grid did not load: list=" + p.isList() + " bookshelf=" + p.isBookshelf() + " group=" + p.engine.group_by);
            clickSizePath(p, folder); selectWait(p, 1, "4.5 KB");
            clickSizePath(p, alpha, Qt.ControlModifier); selectWait(p, 2, "5.5 KB");
            p.engine.set_group("none", true);
            p.engine.toggle_show_hidden(); sizeWait(p, 5, "7.8 KB");
            p.engine.toggle_show_hidden(); sizeWait(p, 4, "7.5 KB");
            p.engine.set_filter("alpha"); sizeWait(p, 1, "1.0 KB");
            p.engine.set_filter("no_such_fixture"); sizeWait(p, 0, "0 B");
            p.engine.set_filter(""); sizeWait(p, 4, "7.5 KB");
            console.log("SIZES_GROUP_FILTER_HIDDEN_PASS");

            p.engine.set_path(sizeFixture.root + "/empty"); sizeWait(p, 0, "0 B");
            p.engine.set_path(sizeFixture.root); sizeWait(p, 4, "7.5 KB");
            clickSizePath(p, alpha); selectWait(p, 1, "1.0 KB");
            console.log("SIZES_MUTATE_ALPHA");
            updateTest.wait(350);
            p.engine.refresh();
            sizeWait(p, 4, "14.5 KB");
            selectWait(p, 1, "8.0 KB");
            console.log("SIZES_EMPTY_AND_REFRESH_PASS");

            p.engine.set_selected_size_paths(JSON.stringify([folder, folder + "/nested.bin", folder]));
            uWait(function() { return p.engine.selection_size_state === "ready"
                && p.engine.selection_size_text === "4.5 KB"; }, "Overlapping roots counted twice");
            p.engine.set_path(sizeFixture.lockedParent);
            uWait(function() { return !p.engine.loading && p.engine.directory_size_state === "partial"; }, "Unreadable folder not marked partial");
            clickSizePath(p, sizeFixture.lockedParent + "/locked");
            uWait(function() { return p.engine.selection_size_state === "partial"; }, "Unreadable selection not marked partial");
            uCheck(uHasText(p, "partial"), "Partial result lacks a visible label");
            p.engine.set_path(sizeFixture.lockedParent + "/locked");
            uWait(function() { return !p.engine.loading && p.engine.directory_size_state === "unavailable"; }, "Failed listing shows an exact total");
            p.engine.set_path(sizeFixture.root); sizeWait(p, 4, "14.5 KB");
            console.log("SIZES_OVERLAP_AND_ERRORS_PASS");

            window.toggleSplit(sizeFixture.root + "/folder");
            uWait(function() { return pane1Loader.item; }, "Second pane missing");
            var right = pane1Loader.item;
            right.engine.set_path(sizeFixture.root + "/folder");
            right.engine.show_hidden = false;
            sizeWait(right, 2, "4.0 KB");
            right.engine.toggle_show_hidden();
            sizeWait(right, 3, "4.5 KB");
            if (right.isList()) right.engine.toggle_view_mode();
            right.engine.set_group("none", true);
            clickSizePath(right, sizeFixture.root + "/folder/nested.bin");
            selectWait(right, 1, "4.0 KB");
            clickSizePath(p, alpha); selectWait(p, 1, "8.0 KB");
            window.width = 640; window.height = 420;
            updateTest.wait(200);
            checkSizeBadges(p); checkSizeBadges(right);
            console.log("SIZES_SPLIT_COMPACT_PASS");
            console.log("ALL_SIZE_TOTALS_UI_PASS");
            Qt.quit();
        } catch (error) {
            console.log("SIZE_TOTALS_UI_FAIL", error.message || error);
            Qt.exit(1);
        }
    }
}
"""


def write_probe_qml(source: Path, sandbox: Path, injected: str) -> Path:
    qml_dir = sandbox / "qml"
    qml_dir.mkdir(parents=True, exist_ok=True)
    for item in (source / "qml").iterdir():
        if item.name != "main.qml":
            (qml_dir / item.name).symlink_to(item)
    main_text = (source / "qml" / "main.qml").read_text(encoding="utf-8")
    main_text = main_text.replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
    probe = qml_dir / "main.qml"
    probe.write_text(main_text.rsplit("}", 1)[0] + "\n" + injected + "\n}\n", encoding="utf-8")
    return probe


def main() -> int:
    binary = sys.argv[1] if len(sys.argv) > 1 else str(ROOT / "target" / "debug" / "loaf")
    with tempfile.TemporaryDirectory(prefix="loaf-size-ui-") as directory:
        sandbox = Path(directory)
        fixture = sandbox / "files"
        folder = fixture / "folder"
        empty = fixture / "empty"
        folder.mkdir(parents=True)
        empty.mkdir(parents=True)
        (fixture / "alpha.bin").write_bytes(b"a" * 1024)
        (fixture / "beta.bin").write_bytes(b"b" * 2048)
        (fixture / ".root-hidden").write_bytes(b"h" * 256)
        (folder / "nested.bin").write_bytes(b"n" * 4096)
        (folder / ".nested-hidden").write_bytes(b"s" * 512)
        (folder / "loop").symlink_to("..")

        locked_parent = sandbox / "permission-fixture"
        locked = locked_parent / "locked"
        locked.mkdir(parents=True)
        (locked / "secret").write_bytes(b"x" * 512)
        locked.chmod(0)

        settings = dict(root=str(fixture), lockedParent=str(locked_parent))
        injected = "property var sizeFixture: (" + json.dumps(settings) + ")\n" + QML
        probe = write_probe_qml(ROOT, sandbox, injected)
        env = os.environ.copy()
        env.update(
            LOAF_QML=str(probe),
            QT_QPA_PLATFORM="offscreen",
            QT_QUICK_BACKEND="software",
            QT_FORCE_STDERR_LOGGING="1",
            QT_QUICK_CONTROLS_STYLE="Basic",
            XDG_CONFIG_HOME=str(sandbox / "config"),
            XDG_CACHE_HOME=str(sandbox / "cache"),
            XDG_DATA_HOME=str(sandbox / "data"),
        )
        process = subprocess.Popen(
            [binary, "--new-window", "--verbose", str(fixture)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            bufsize=0,
        )
        output = []
        deadline = time.monotonic() + 35
        try:
            while time.monotonic() < deadline:
                ready, _, _ = select.select([process.stdout], [], [], 0.1)
                if ready:
                    line = process.stdout.readline().decode(errors="replace")
                    if line:
                        output.append(line)
                        if "SIZES_MUTATE_ALPHA" in line:
                            (fixture / "alpha.bin").write_bytes(b"x" * 8192)
                if process.poll() is not None:
                    output.append(process.stdout.read().decode(errors="replace"))
                    break
            else:
                process.kill()
                raise AssertionError("UI test timed out:\n" + "".join(output)[-2500:])
        finally:
            locked.chmod(0o755)
            if process.poll() is None:
                process.kill()
            process.wait()
        text = "".join(output)
        print(text)
        assert process.returncode == 0 and "ALL_SIZE_TOTALS_UI_PASS" in text, text[-2500:]
        assert not any(m in text for m in ["SIZE_TOTALS_UI_FAIL", "ReferenceError:", "TypeError:"]), text[-2500:]
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
