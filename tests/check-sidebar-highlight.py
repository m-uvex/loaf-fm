#!/usr/bin/env python3
"""Check sidebar selection highlight overshoot, power modes, and viewport clipping.

Build first with cargo build. Requires QtTest QML.
"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


QML = r'''
TestCase { id: sidebarTest; when: false }
Timer { interval: 200; running: true; onTriggered: {
    try {
        function check(ok, message) { if (!ok) throw new Error(message); }
        function until(predicate, message, timeout) {
            for (var i = 0; i < (timeout || 3000) / 20 && !predicate(); ++i) sidebarTest.wait(20);
            check(predicate(), message);
        }
        function find(item, predicate) {
            if (predicate(item)) return item;
            var children = item.children || [];
            for (var i = 0; i < children.length; ++i) {
                var result = find(children[i], predicate);
                if (result) return result;
            }
            return null;
        }
        function clickButton(label) {
            var button = find(sidebar, function(node) {
                return node.accessibleName === label && typeof node.clicked === "function";
            });
            check(button, "Sidebar button missing: " + label);
            sidebarTest.mouseClick(button, button.width / 2, button.height / 2, Qt.LeftButton);
            return button;
        }

        window.width = 960;
        window.height = 640;
        theme.lowPowerSetting = "off";
        theme.reduceMotionSetting = false;
        sidebar.expanded = true;
        sidebarTest.wait(300);

        var highlight = find(sidebar, function(node) {
            return typeof node.targetY === "number" && typeof node.targetHeight === "number";
        });
        check(highlight, "Selection highlight missing");
        var placeList = find(sidebar, function(node) {
            return node.model !== undefined && typeof node.itemAtIndex === "function";
        });
        check(placeList, "Sidebar placeList missing");

        function waitSettled() {
            until(function() { return Math.abs(highlight.y - highlight.targetY) < 0.2; }, "Highlight did not settle");
        }

        // Overshoot bounce in normal mode from Home down to Downloads (within placeList).
        clickButton(qsTr("Home"));
        until(function() { return sidebar.activeId === "home"; }, "Home did not activate");
        waitSettled();
        var homeY = highlight.y;
        clickButton(qsTr("Downloads"));
        until(function() { return sidebar.activeId !== "home"; }, "Downloads did not activate");
        var maxObservedY = highlight.y;
        var started = Date.now();
        while (Date.now() - started < 450) {
            sidebarTest.wait(8);
            if (highlight.y > maxObservedY) maxObservedY = highlight.y;
        }
        waitSettled();
        check(highlight.targetY > homeY && maxObservedY > highlight.targetY,
            "OutBack highlight did not overshoot target: max=" + maxObservedY + " target=" + highlight.targetY);
        console.log("SIDEBAR_OVERSHOOT_PASS");

        // Rapid retargeting, expand/collapse, and instant snap in Reduce Motion / low-power mode.
        clickButton(qsTr("Home"));
        clickButton(qsTr("Settings"));
        clickButton(qsTr("Home"));
        waitSettled();

        theme.reduceMotionSetting = true;
        clickButton(qsTr("Settings"));
        until(function() { return sidebar.activeId === "settings"; }, "Settings did not activate");
        check(Math.abs(highlight.y - highlight.targetY) < 0.2, "Reduce Motion did not snap highlight");
        theme.reduceMotionSetting = false;

        theme.lowPowerSetting = "on";
        clickButton(qsTr("Home"));
        until(function() { return sidebar.activeId === "home"; }, "Home did not activate in low power");
        check(Math.abs(highlight.y - highlight.targetY) < 0.2, "Low-power mode did not snap highlight");
        sidebar.expanded = false;
        sidebarTest.wait(40);
        check(Math.abs(highlight.width - 44) < 0.2, "Low-power mode did not snap highlight width");
        sidebar.expanded = true;
        sidebarTest.wait(40);
        theme.lowPowerSetting = "off";

        sidebar.expanded = false;
        until(function() { return Math.abs(highlight.width - 44) < 0.5; }, "Highlight width did not collapse");
        waitSettled();
        sidebar.expanded = true;
        until(function() { return Math.abs(highlight.width - (sidebar.width - 24)) < 0.5; }, "Highlight width did not expand");
        waitSettled();
        console.log("SIDEBAR_MODES_RETARGET_PASS");

        // Overflow the list at minimum height with temporary bookmarks and verify pressed scale + viewport clamping.
        window.height = 420;
        sidebarTest.wait(100);
        var beforeBookmarks = placeList.count;
        for (var b = 0; b < 10; ++b) core.add_bookmark(BOOKMARKS[b]);
        until(function() { return placeList.count >= beforeBookmarks + 10; }, "Bookmarks did not populate");
        sidebarTest.wait(120);
        var lastIdx = placeList.count - 1;
        while (lastIdx >= 0 && placeList.model[lastIdx].kind === "section") --lastIdx;
        check(lastIdx >= 0, "No non-section row found");
        placeList.positionViewAtIndex(lastIdx, ListView.Contain);
        placeList.forceLayout();
        sidebarTest.wait(100);
        var lastItem = placeList.itemAtIndex(lastIdx);
        check(lastItem && lastItem.button, "Last row delegate missing at " + lastIdx);
        var lastId = placeList.model[lastIdx].id;
        sidebar.activeId = lastId;
        sidebarTest.wait(60);
        waitSettled();

        // Holding press scales RailButton to 0.94; highlight must remain visible at the bottom edge.
        sidebarTest.mousePress(lastItem.button, lastItem.button.width / 2, lastItem.button.height / 2, Qt.LeftButton);
        sidebarTest.wait(60);
        sidebar.updateHighlight();
        check(highlight.targetY >= 0, "Pressed scale hid bottom highlight");
        // Release outside the button so real drives are never activated on click.
        sidebarTest.mouseMove(sidebar, 10, 10, 10, Qt.LeftButton);
        sidebarTest.mouseRelease(sidebar, 10, 10, Qt.LeftButton);
        sidebarTest.wait(60);

        // Partial bottom clipping clamps height to the visible portion; fully offscreen hides it.
        var baseContentY = placeList.contentY;
        placeList.contentY = baseContentY - 20;
        sidebar.updateHighlight();
        check(highlight.targetY > 0 && Math.abs(highlight.targetHeight - (sidebar.itemHeight - 20)) < 1.0,
            "Partial bottom highlight height mismatch: " + highlight.targetHeight);
        placeList.contentY = baseContentY - 100;
        sidebar.updateHighlight();
        check(highlight.targetY === -100, "Fully offscreen highlight was not hidden");

        // Activating an offscreen entry autoscrolls it into view and restores the highlight.
        sidebar.activeId = "home";
        until(function() { return highlight.targetY >= 0 && Math.abs(highlight.targetHeight - 44) < 1.0; },
            "Activating offscreen Home entry did not autoscroll into view");
        console.log("SIDEBAR_CLIP_PRESSED_PASS");
        console.log("ALL_SIDEBAR_HIGHLIGHT_TESTS_PASS");
        Qt.quit();
    } catch (error) {
        console.error("SIDEBAR_HIGHLIGHT_FAILURE", error);
        Qt.exit(1);
    }
} }
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    binary = (args.binary or root / "target/debug/loaf").resolve()
    with tempfile.TemporaryDirectory(prefix="loaf-sidebar-highlight-") as directory:
        sandbox = Path(directory)
        bookmarks = []
        for idx in range(10):
            folder = sandbox / f"Folder {idx:02d}"
            folder.mkdir()
            bookmarks.append(str(folder))
        for entry in (root / "qml").iterdir():
            if entry.name != "main.qml":
                (sandbox / entry.name).symlink_to(entry)
        source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
        (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + QML.replace("BOOKMARKS", json.dumps(bookmarks)) + "}\n")
        env = os.environ.copy()
        env.pop("QT_LOGGING_RULES", None)
        env.update(
            LOAF_QML=str(sandbox / "main.qml"),
            QT_QPA_PLATFORM="offscreen",
            QT_QUICK_BACKEND="software",
            QT_QUICK_CONTROLS_STYLE="Basic",
            QT_FORCE_STDERR_LOGGING="1",
        )
        for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            path = sandbox / key
            path.mkdir()
            env[key] = str(path)
        result = subprocess.run([str(binary), "--new-window"], env=env, capture_output=True, text=True, timeout=30)
        output = result.stdout + result.stderr
        assert result.returncode == 0 and "ALL_SIDEBAR_HIGHLIGHT_TESTS_PASS" in output, output
        assert not any(err in output for err in ("SIDEBAR_HIGHLIGHT_FAILURE", "Binding loop detected", "ReferenceError:", "TypeError:")), output
        print(output)


if __name__ == "__main__":
    main()
