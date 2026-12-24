#!/usr/bin/env python3
"""Input-driven tab reorder checks; build first. Requires QtTest and a C++ compiler.

Use a dedicated session for --platform wayland: desktop focus changes cancel drags.
"""

import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile


QML = r'''
TestCase { id: reorderTest; when: false }
Timer { interval: 200; running: true; onTriggered: {
    try {
        function check(ok, message) { if (!ok) throw new Error(message); }
        function until(predicate, message, timeout) {
            for (var i = 0; i < (timeout || 4000) / 25 && !predicate(); ++i) reorderTest.wait(25);
            if (!predicate()) console.log("TAB_WAIT_STATE", tabStrip.reordering, tabStrip.pressedTab, tabStrip.contentX, tabStrip.originX);
            check(predicate(), message);
        }
        function find(item, predicate) {
            if (predicate(item)) return item;
            var children = item.children || [];
            for (var i = 0; i < children.length; ++i) {
                var found = find(children[i], predicate); if (found) return found;
            }
            return null;
        }
        function tab(i) { var item = tabStrip.itemAtIndex(i); check(item, "Missing tab " + i); return item; }
        function center(i) { var t = tab(i); return t.x - tabStrip.contentX + t.width / 2; }
        function press(i) { reorderTest.mousePress(tabStrip, center(i), 17, Qt.LeftButton); }
        function move(x) { reorderTest.mouseMove(tabStrip, x, 17, 15, Qt.LeftButton); }
        function release(x) { reorderTest.mouseRelease(tabStrip, x, 17, Qt.LeftButton); reorderTest.wait(50); }
        function drag(from, to) {
            tabStrip.forceLayout(); reorderTest.wait(50);
            var start = center(from), end = center(to) + (from < to ? 12 : -12);
            press(from);
            for (var step = 1; step <= 8; ++step) {
                end = center(to) + (from < to ? 12 : -12);
                move(start + (end - start) * step / 8);
            }
            release(end);
        }
        function order() { return window.tabs.slice(); }
        function unchanged(before) { return before.length === window.tabs.length && before.every(function(t, i) { return window.tabs[i] === t; }); }
        window.width = 1280; window.height = 800;
        theme.reduceMotionSetting = true;
        theme.lowPowerSetting = __LOW_POWER_SETTING__;
        pane0.engine.set_path(TESTDIR + "/A"); window.saveCurrentTab();
        window.newTab(TESTDIR + "/Medium folder name");
        window.newTab(TESTDIR + "/A much longer folder name for width coverage");
        reorderTest.wait(200); window.switchTab(1); reorderTest.wait(100);
        pane0.selectPaths([TESTDIR + "/Medium folder name/selected.txt"]);
        check(pane0.selectedCount === 1, "Selection fixture failed");
        var original = order(), active = original[1], state = pane0.engine.get_state();
        for (var power of ["on", "off"]) {
            theme.lowPowerSetting = power;
            theme.reduceMotionSetting = power === "on";
            reorderTest.wait(300); tabStrip.forceLayout();
            var source = tab(0), neighbor = tab(1);
            var sourceStart = source.x - tabStrip.contentX;
            var neighborStart = neighbor.x - tabStrip.contentX;
            var pointer = center(2) + 12;
            var grabbedAt = center(0) - sourceStart;
            press(0); move(pointer);
            if (power === "on") {
                check(tabInsertionMarker.visible, "Low-power insertion marker missing");
                check(Math.abs(source.mapToItem(tabStrip, 0, 0).x - sourceStart) < 1, "Low-power tab should stay in its slot");
                check(Math.abs(neighbor.mapToItem(tabStrip, 0, 0).x - neighborStart) < 1, "Low-power neighbors should not move while dragging");
            } else {
                check(Math.abs(source.mapToItem(tabStrip, 0, 0).x + grabbedAt - pointer) < 1, "Normal-mode tab did not follow pointer");
                check(source.opacity === 1 && source.z > neighbor.z, "Dragged tab must stay visible above neighbors");
                check(!tabInsertionMarker.visible, "Normal drag retained low-power insertion marker");
                reorderTest.wait(40);
                var intermediate = neighbor.mapToItem(tabStrip, 0, 0).x;
                check(intermediate < neighborStart && intermediate > neighborStart - source.width - tabStrip.spacing,
                    "Normal-mode neighbors did not animate into gap");
                reorderTest.wait(250);
                check(Math.abs(neighbor.mapToItem(tabStrip, 0, 0).x - (neighborStart - source.width - tabStrip.spacing)) < 1,
                    "Neighbor gap has wrong width");
                if (ARTIFACTS) reorderTest.grabImage(window.contentItem).save(ARTIFACTS + "/normal-drag.png");
                theme.reduceMotionSetting = true;
                move(center(0)); reorderTest.wait(30);
                check(Math.abs(neighbor.mapToItem(tabStrip, 0, 0).x - neighborStart) < 1, "Reduce-motion gap did not update immediately");
                theme.lowPowerSetting = "on"; reorderTest.wait(30);
                check(tabInsertionMarker.visible && Math.abs(source.mapToItem(tabStrip, 0, 0).x - sourceStart) < 1,
                    "Changing power mode left a floating tab");
            }
            if (power === "on" && ARTIFACTS) reorderTest.grabImage(window.contentItem).save(ARTIFACTS + "/low-power-drag.png");
            tabStrip.cancelReorder(); release(pointer);
            check(unchanged(original) && Math.abs(source.mapToItem(tabStrip, 0, 0).x - sourceStart) < 1,
                "Cancelled visual drag left stale order or transforms");
            check(Math.abs(neighbor.mapToItem(tabStrip, 0, 0).x - neighborStart) < 1, "Cancel left a shifted neighbor");
        }
        theme.lowPowerSetting = "off"; theme.reduceMotionSetting = false; reorderTest.wait(250);
        var lastPointer = center(2) + 32;
        press(2); move(lastPointer);
        check(tabStrip.visualReorder, "Last-tab drag did not start");
        for (var i = 0; i < 2; ++i)
            check(Math.abs(tab(i).mapToItem(tabStrip, 0, 0).x - (tab(i).x - tabStrip.contentX)) < 1,
                "Earlier tab shifted when dragging the last tab to the right");
        release(lastPointer);
        var draggedWidth = tab(0).width;
        drag(0, 2);
        check(window.tabs[2] === original[0] && Math.abs(tab(2).width - draggedWidth) < 1, "Animated drop stretched the dragged tab");
        for (var i = 0; i < 3; ++i)
            check(Math.abs(tab(i).mapToItem(tabStrip, 0, 0).x - (tab(i).x - tabStrip.contentX)) < 1, "Drop left a stale transform");
        reorderTest.wait(200); drag(2, 0); reorderTest.wait(200);
        check(unchanged(original), "Animated drag did not restore original order");
        theme.lowPowerSetting = __LOW_POWER_SETTING__; theme.reduceMotionSetting = true;
        console.log("TAB_DRAG_VISUAL_POWER_MODES_PASS");
        drag(0, 2);
        check(window.tabs[2] === original[0], "Left drag did not reorder tab to the right");
        check(window.tabs[window.currentTab] === active && pane0.engine.get_state() === state, "Reorder changed active pane state");
        check(tabStrip.contentX === tabStrip.originX, "Tab drag panned the strip");
        drag(2, 0); check(unchanged(original), "Leftward drag did not restore order");
        drag(1, 0);
        check(window.tabs[window.currentTab] === active && window.currentTab === 0, "Active tab identity lost");
        check(pane0.engine.get_state() === state, "Active-tab move reloaded pane");
        check(pane0.selectedCount === 1, "Reordering cleared selection");
        console.log("TAB_REORDER_IDENTITY_PASS");

        var target = window.tabs.indexOf(original[0]);
        var area = find(tab(target), function(item) { return typeof item.dropUrls === "function"; });
        check(area, "File-drop target missing after reorder");
        var action = DropEventInjector.deliverDrop(area, ["file://" + TESTDIR + "/drop-source.txt"], area.width / 2, 17);
        check(action === Qt.CopyAction, "Native file drop rejected after reorder");
        until(function() { return nativeBridge.fileExists(TESTDIR + "/A/drop-source.txt"); }, "File drop reached wrong reordered tab");
        check(!nativeBridge.fileExists(TESTDIR + "/drop-source.txt"), "File move did not remove source");
        console.log("TAB_REORDER_FILE_DROP_PASS");

        reorderTest.mouseClick(tabStrip, center(2), 17, Qt.LeftButton);
        check(window.currentTab === 2, "Plain tab click failed");
        reorderTest.mouseDoubleClickSequence(tabStrip, center(1), 17, Qt.LeftButton);
        reorderTest.wait(100);
        check(window.tabs.length === 4 && window.currentTab === 2 && pane0.engine.current_path === TESTDIR + "/A",
            "Double-click on an inactive tab duplicated the wrong folder");
        window.closeTab(2);
        reorderTest.wait(100);
        var beforeClose = window.tabs.length;
        reorderTest.mouseClick(tabStrip, center(0), 17, Qt.MiddleButton); reorderTest.wait(100);
        check(window.tabs.length === beforeClose - 1, "Middle-click close failed");
        var close = find(tab(0), function(item) { return item.accessibleName === qsTr("Close tab"); });
        check(close, "Close button missing");
        var beforeButtonDrag = order();
        reorderTest.mousePress(close, close.width / 2, close.height / 2, Qt.LeftButton);
        move(center(1)); release(center(1));
        check(unchanged(beforeButtonDrag), "Dragging a close button changed tabs");
        reorderTest.mouseClick(close, close.width / 2, close.height / 2, Qt.LeftButton); reorderTest.wait(100);
        check(window.tabs.length === beforeClose - 2, "Close-button click failed");
        // The strip is hidden with one tab; create a second before testing its footer.
        window.newTab(TESTDIR + "/A"); reorderTest.wait(100);
        var plus = find(tabStrip.footerItem, function(item) { return item.accessibleName === qsTr("New tab"); });
        var beforeNew = window.tabs.length;
        reorderTest.mouseClick(plus, plus.width / 2, plus.height / 2, Qt.LeftButton); reorderTest.wait(100);
        check(window.tabs.length === beforeNew + 1, "New-tab button failed");

        window.newTab("settings://"); reorderTest.wait(150);
        var settings = window.tabs[window.currentTab];
        drag(window.currentTab, 0);
        check(window.tabs[0] === settings && window.activeView === "settings", "Settings tab state lost");
        window.newTab("pc://"); reorderTest.wait(150);
        var pc = window.tabs[window.currentTab];
        drag(window.currentTab, 0);
        check(window.tabs[0] === pc && window.activeView === "pc", "PC tab state lost");
        window.newTab(TESTDIR + "/A"); window.toggleSplit();
        until(function() { return pane1Loader.item !== null; }, "Split pane did not load");
        pane1Loader.item.engine.set_path(TESTDIR + "/Medium folder name");
        window.setActivePane(pane1Loader.item); window.saveCurrentTab(); reorderTest.wait(150);
        var split = window.tabs[window.currentTab], rightPane = window.activePane;
        drag(window.currentTab, 0);
        check(window.tabs[0] === split && window.splitView && window.activePane === rightPane, "Split tab lost pane state");
        check(pane1Loader.item.engine.current_path === TESTDIR + "/Medium folder name", "Split right folder changed");
        var leftLabel = find(tab(0), function(item) { return item.text === "A"; });
        var rightLabel = find(tab(0), function(item) { return item.text === "Medium folder name"; });
        reorderTest.mouseClick(leftLabel, leftLabel.width / 2, leftLabel.height / 2, Qt.LeftButton);
        check(window.activePane === pane0, "Split left-tab click failed after reorder");
        reorderTest.mouseClick(rightLabel, rightLabel.width / 2, rightLabel.height / 2, Qt.LeftButton);
        check(window.activePane === rightPane, "Split right-tab click failed after reorder");
        var originalCount = window.tabs.length;
        reorderTest.mouseDoubleClickSequence(rightLabel, rightLabel.width / 2, rightLabel.height / 2, Qt.LeftButton);
        reorderTest.wait(100);
        check(window.tabs.length === originalCount + 1 && window.currentTab === 1, "Double-click must add one adjacent tab");
        check(window.tabs[0] === split && window.tabs[1] !== split && window.tabs[1].states !== split.states,
            "Duplicate shares mutable tab state");
        check(window.splitView && window.activePane === rightPane && pane0.engine.current_path === TESTDIR + "/A"
            && rightPane.engine.current_path === TESTDIR + "/Medium folder name", "Split state not duplicated");
        rightPane.engine.set_path(TESTDIR + "/A");
        window.switchTab(0);
        check(rightPane.engine.current_path === TESTDIR + "/Medium folder name", "Changing the copy changed the original");
        window.closeTab(1);
        reorderTest.wait(100);
        window.saveSession();
        var saved = JSON.parse(core.get_setting("session"));
        check(saved.current === window.currentTab && saved.tabs[0].split, "Reordered session not saved");
        console.log("TAB_REORDER_CONTROLS_STATES_PASS");

        window.width = 640; window.height = 480;
        while (window.tabs.length < 10) window.newTab(TESTDIR + "/Medium folder name");
        reorderTest.wait(200); tabStrip.forceLayout(); tabStrip.positionViewAtBeginning();
        check(tabStrip.contentWidth > tabStrip.width, "Overflow fixture did not overflow");
        reorderTest.mouseWheel(tabStrip, 35, 17, 0, -120); reorderTest.wait(250);
        check(tabStrip.contentX > tabStrip.originX, "Vertical wheel did not scroll tabs horizontally");
        var firstScroll = tabStrip.contentX;
        reorderTest.mouseWheel(tabStrip, 35, 17, -120, 0); reorderTest.wait(250);
        check(tabStrip.contentX > firstScroll, "Horizontal wheel did not scroll tabs");
        reorderTest.mouseWheel(tabStrip, 35, 17, 0, 120000); reorderTest.wait(250);
        check(Math.abs(tabStrip.contentX - tabStrip.originX) < 1, "Wheel escaped left bound");
        reorderTest.mouseWheel(tabStrip, 35, 17, 0, -120000); reorderTest.wait(250);
        check(Math.abs(tabStrip.contentX - (tabStrip.originX + tabStrip.contentWidth - tabStrip.width)) < 1, "Wheel escaped right bound");
        console.log("TAB_WHEEL_BOTH_AXES_BOUNDS_PASS");

        nativeBridge.cancelScrollAnimation(); tabStrip.positionViewAtBeginning(); reorderTest.wait(100);
        var first = window.tabs[0];
        press(0); move(tabStrip.width - 2);
        check(tabStrip.visualReorder ? !tabInsertionMarker.visible
            : (tabInsertionMarker.visible && tabInsertionMarker.x + tabInsertionMarker.width <= tabStrip.width), "Right insertion marker clipped");
        until(function() { return tabStrip.contentX >= tabStrip.originX + tabStrip.contentWidth - tabStrip.width - 1; }, "Edge drag did not scroll right", 6500);
        release(tabStrip.width - 2);
        check(window.tabs[window.tabs.length - 1] === first, "Edge drag did not move tab to end");
        reorderTest.wait(100);
        press(window.tabs.length - 1); move(2);
        check(tabStrip.visualReorder ? !tabInsertionMarker.visible
            : (tabInsertionMarker.visible && tabInsertionMarker.x >= 0), "Left insertion marker clipped");
        until(function() { return tabStrip.contentX <= tabStrip.originX + 1; }, "Edge drag did not scroll left", 6500);
        release(2); check(window.tabs[0] === first, "Edge drag did not move tab to beginning");
        var beforeCancel = order(); press(0); move(tabStrip.width - 2);
        reorderTest.wait(100);
        // Native Wayland test windows may remain inactive; never steal desktop focus.
        if (window.active) {
            reorderTest.keyClick(Qt.Key_Escape); reorderTest.wait(100);
            console.log("TAB_ESCAPE_INPUT_PASS");
        } else {
            tabStrip.cancelReorder();
            console.log("TAB_CANCEL_HANDLER_PASS_WINDOW_INACTIVE");
        }
        check(!tabStrip.reordering, "Escape did not cancel reordering");
        var stopped = tabStrip.contentX; reorderTest.wait(100);
        check(tabStrip.contentX === stopped, "Edge timer continued after Escape");
        release(tabStrip.width - 2); check(unchanged(beforeCancel), "Cancelled drag changed tab order");
        check(!tabStrip.reordering && tabStrip.pressedTab === -1, "Drag state leaked");
        nativeBridge.cancelScrollAnimation(); tabStrip.positionViewAtBeginning(); reorderTest.wait(100);
        var beforeOutside = order(); press(0); move(80);
        reorderTest.mouseMove(tabStrip, 80, 100, 15, Qt.LeftButton);
        reorderTest.mouseRelease(tabStrip, 80, 100, Qt.LeftButton); reorderTest.wait(100);
        check(unchanged(beforeOutside) && !tabStrip.reordering, "Outside release did not cancel");
        press(0); move(tabStrip.width - 2); reorderTest.wait(50);
        var closeDuringDrag = window.tabs.length;
        // Buttons were clicked above; check the shared close action during a held drag.
        window.closeTab(window.currentTab); reorderTest.wait(100);
        check(window.tabs.length === closeDuringDrag - 1 && !tabStrip.reordering, "Closing a tab left drag active");
        release(tabStrip.width - 2);
        console.log("TAB_EDGE_SCROLL_CANCEL_PASS");
        console.log("ALL_TAB_REORDER_TESTS_PASS"); Qt.quit();
    } catch (error) { console.error("TAB_REORDER_FAILURE", error); Qt.quit(); }
} }
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--platform", default="offscreen", choices=("offscreen", "wayland"))
    parser.add_argument("--log", type=Path)
    parser.add_argument("--low-power", choices=("auto", "on", "off"), default="auto")
    parser.add_argument("--artifacts", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    binary = (args.binary or root / "target/debug/loaf").resolve()
    if args.artifacts: args.artifacts.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="loaf-tab-reorder-") as directory:
        sandbox = Path(directory)
        files = sandbox / "files"
        for name in ("A", "Medium folder name", "A much longer folder name for width coverage"):
            (files / name).mkdir(parents=True)
            (files / name / "selected.txt").write_text("Temporary selection fixture")
        (files / "drop-source.txt").write_text("Temporary reorder/drop test")
        fixture = sandbox / "drop_event_injector.cpp"
        shutil.copyfile(root / "tests/fixtures/drop_event_injector.cpp", fixture)
        libexec = subprocess.check_output(["pkg-config", "--variable=libexecdir", "Qt6Core"], text=True).strip()
        subprocess.run([str(Path(libexec) / "moc"), str(fixture), "-o", str(fixture.with_suffix(".moc"))], check=True, capture_output=True)
        flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "Qt6Core", "Qt6Gui", "Qt6Qml", "Qt6Quick"], text=True))
        library = sandbox / "drop-injector.so"
        subprocess.run([*shlex.split(os.environ.get("CXX", "c++")), "-std=c++17", "-shared", "-fPIC", str(fixture), "-o", str(library), *flags], check=True, capture_output=True)
        for item in (root / "qml").iterdir():
            if item.name != "main.qml": (sandbox / item.name).symlink_to(item)
        source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest\nimport loaf.test 1.0", 1)
        harness = QML.replace("TESTDIR", json.dumps(str(files))).replace("__LOW_POWER_SETTING__", json.dumps(args.low_power))
        harness = harness.replace("ARTIFACTS", json.dumps(str(args.artifacts.resolve()) if args.artifacts else ""))
        (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + harness + "}\n")
        env = os.environ.copy()
        env.pop("QT_LOGGING_RULES", None)
        env.update(LOAF_QML=str(sandbox / "main.qml"), LD_PRELOAD=str(library), QT_QPA_PLATFORM=args.platform, QT_QUICK_CONTROLS_STYLE="Basic", QT_FORCE_STDERR_LOGGING="1")
        if args.platform == "offscreen": env["QT_QUICK_BACKEND"] = "software"
        for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            path = sandbox / key; path.mkdir(); env[key] = str(path)
        result = subprocess.run([str(binary), "--new-window"], env=env, capture_output=True, text=True, timeout=50)
        output = result.stdout + result.stderr
        if args.log: args.log.write_text(output)
        assert result.returncode == 0 and "ALL_TAB_REORDER_TESTS_PASS" in output, output
        assert not any(s in output for s in ("TAB_REORDER_FAILURE", "Binding loop detected", "ReferenceError:", "TypeError:")), output
        print(output)


if __name__ == "__main__":
    main()
