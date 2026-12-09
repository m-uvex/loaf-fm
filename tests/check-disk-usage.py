#!/usr/bin/env python3
"""Offscreen UI test for Disk Usage analyzer in Properties > Storage.

Exercises genuine QtTest mouse/keyboard routing against a disposable temp fixture.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

QML = r"""
TestCase {
    id: duTest
    when: false
}

function duCheck(cond, msg) {
    if (!cond)
        throw new Error(msg || "Disk usage check failed");
}

function duWait(pred, msg, timeoutMs) {
    var deadline = Date.now() + (timeoutMs || 8000);
    while (Date.now() < deadline) {
        if (pred())
            return;
        duTest.wait(30);
    }
    throw new Error(msg || "Timed out waiting for condition");
}

function duFind(root, pred) {
    if (!root)
        return null;
    if (pred(root))
        return root;
    var ch = root.children || [];
    for (var i = 0; i < ch.length; i++) {
        var hit = duFind(ch[i], pred);
        if (hit)
            return hit;
    }
    return null;
}

function clickMenuEntry(menuRoot, label) {
    duWait(function() { return menuRoot && menuRoot.opened && menuRoot.visible && menuRoot.contentItem; }, "Context menu did not open for " + label);
    duTest.wait(80);
    var idx = -1;
    var model = menuRoot.model || [];
    for (var i = 0; i < model.length; i++) {
        if (model[i] && model[i].text === label) {
            idx = i;
            break;
        }
    }
    duCheck(idx >= 0, "Menu entry not in model: " + label);
    var wrapper = menuRoot.rowWrapperFor(idx);
    duTest.wait(40);
    wrapper = menuRoot.rowWrapperFor(idx);
    duCheck(wrapper && wrapper.visible, "Menu row wrapper not visible: " + label);
    var hit = duFind(wrapper, function(n) { return n.visible && typeof n.text === "string" && n.text === label; }) || wrapper;
    duTest.mouseClick(hit, hit.width / 2, hit.height / 2, Qt.LeftButton);
    duTest.wait(150);
}

function scrollIntoView(item) {
    var p = item ? item.parent : null;
    while (p && p.contentY === undefined)
        p = p.parent;
    if (!p)
        return;
    var pt = item.mapToItem(p.contentItem, 0, 0);
    if (pt.y < p.contentY)
        p.contentY = Math.max(0, pt.y - 12);
    else if (pt.y + item.height > p.contentY + p.height)
        p.contentY = Math.min(Math.max(0, p.contentHeight - p.height), pt.y + item.height - p.height + 12);
    duTest.wait(40);
}

function rightClickItem(p, itemPath) {
    var row = p.engine.row_of(itemPath);
    duCheck(row >= 0, "Missing row for " + itemPath);
    p.ensureVisible(row);
    duTest.wait(40);
    var card = p.isList()
        ? p.listView.itemAtIndex(row)
        : duFind(p.gridView.contentItem, function(n) { return n.itemPath === itemPath; });
    duCheck(card, "Missing rendered item for " + itemPath);
    var pt = card.mapToItem(p, Math.min(card.width / 2, 80), card.height / 2);
    duTest.mouseClick(p, pt.x, pt.y, Qt.RightButton);
}

Timer {
    interval: 180
    running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            theme.lowPowerSetting = "on";
            window.width = 1080;
            window.height = 760;

            var p = pane0;
            p.engine.show_hidden = true;
            p.engine.set_group("none", true);
            p.engine.set_sort("name", true);
            if (p.isList())
                p.engine.toggle_view_mode();
            duCheck(p.engine.set_path(duFixture.root), "Failed to open fixture root");
            duWait(function() { return !p.engine.loading && p.engine.item_count >= 5; }, "Fixture directory did not finish loading");

            var alphaPath = duFixture.root + "/alpha";
            var filePath = alphaPath + "/sub_big.bin";

            // 1. Default Properties on folder item opens Overview (tab 0), and Storage shows explicit Analyze button.
            rightClickItem(p, alphaPath);
            clickMenuEntry(contextMenuLoader.item, qsTr("Properties"));
            duWait(function() { return propsDialogLoader.item && propsDialogLoader.item.opened; }, "Properties dialog did not open");
            var dlg = propsDialogLoader.item;
            duCheck(dlg.tab === 0, "Default Properties must open Overview (0), got " + dlg.tab);
            theme.lowPowerSetting = "off";
            theme.reduceMotionSetting = false;
            var overviewWidth = dlg.width;
            var overviewHeight = dlg.height;
            var storageWidth = Math.min(window.width - 64, 860);
            var storagePill = duFind(dlg.contentItem, function(n) {
                return n.visible && n.Accessible.role === Accessible.RadioButton && n.Accessible.name === qsTr("Storage");
            });
            duCheck(storagePill, "Storage tab pill not found");
            duTest.mouseClick(storagePill, storagePill.width / 2, storagePill.height / 2, Qt.LeftButton);
            duWait(function() { return dlg.tab === 5; }, "Failed to switch to Storage tab");
            duWait(function() { return dlg.width > overviewWidth && dlg.width < storageWidth && dlg.height > overviewHeight; },
                "Storage should expand through intermediate sizes");
            duWait(function() { return dlg.width === storageWidth; }, "Storage did not settle at its full width");
            var analyzeBtn = duFind(dlg.contentItem, function(n) { return n.objectName === "diskUsageAnalyzeBtn"; });
            duCheck(analyzeBtn && analyzeBtn.visible, "Explicit Analyze Disk Usage button missing in Storage");
            scrollIntoView(analyzeBtn);
            duTest.mouseClick(analyzeBtn, analyzeBtn.width / 2, analyzeBtn.height / 2, Qt.LeftButton);
            var duView = duFind(dlg.contentItem, function(n) { return n.hasOwnProperty("activeScanId"); });
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Manual Analyze button scan did not finish");
            dlg.close();
            duWait(function() { return !dlg.visible; }, "Dialog did not close");
            console.log("DU_DEFAULT_PROPERTIES_OVERVIEW_PASS");

            // 1b. File item is not eligible for disk usage analysis.
            p.engine.set_path(alphaPath);
            duWait(function() { return !p.engine.loading && p.engine.row_of(filePath) >= 0; }, "Alpha did not load");
            rightClickItem(p, filePath);
            duWait(function() { return contextMenuLoader.item && contextMenuLoader.item.opened; }, "File menu did not open");
            var fileModel = contextMenuLoader.item.model || [];
            duCheck(!fileModel.some(function(m) { return m && m.text === qsTr("Analyze Disk Usage"); }), "File must not offer Analyze Disk Usage");
            contextMenuLoader.item.close();
            duWait(function() { return !contextMenuLoader.item.visible; }, "File menu did not close");
            p.engine.set_path(duFixture.root);
            duWait(function() { return !p.engine.loading && p.engine.item_count >= 5; }, "Root did not reload");

            // 2. Folder item right-click -> Analyze Disk Usage opens Storage (tab 5) and scans.
            rightClickItem(p, alphaPath);
            clickMenuEntry(contextMenuLoader.item, qsTr("Analyze Disk Usage"));
            duWait(function() { return propsDialogLoader.item && propsDialogLoader.item.visible; }, "Properties dialog did not open from item Analyze");
            dlg = propsDialogLoader.item;
            duCheck(dlg.tab === 5, "Analyze Disk Usage must open Storage (5), got " + dlg.tab);

            var duView = duFind(dlg.contentItem, function(n) { return n.hasOwnProperty("activeScanId"); });
            duCheck(duView, "DiskUsageView missing inside Properties > Storage");
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Item disk usage scan did not finish");
            duWait(function() { return dlg.opened; }, "Storage dialog did not finish opening");
            duCheck(duView.focusData.focus_path === alphaPath, "Unexpected focus_path: " + duView.focusData.focus_path);
            duCheck(duView.entries.some(function(e) { return e.name === "nested"; }), "Missing nested folder in alpha scan");

            // Switching away from Storage cancels any running scan and returns cleanly.
            var overviewPill = duFind(dlg.contentItem, function(n) {
                return n.visible && n.Accessible.role === Accessible.RadioButton && n.Accessible.name === qsTr("Overview");
            });
            duCheck(overviewPill, "Overview tab pill not found");
            duTest.mouseClick(overviewPill, overviewPill.width / 2, overviewPill.height / 2, Qt.LeftButton);
            duWait(function() { return dlg.tab === 0; }, "Failed to switch back to Overview tab");
            duWait(function() { return dlg.width < storageWidth && dlg.width > overviewWidth; },
                "Overview should shrink through intermediate widths");
            duWait(function() { return dlg.width === overviewWidth && dlg.height === overviewHeight; },
                "Overview retained the expanded Storage dimensions");
            dlg.openTab(5);
            duWait(function() { return dlg.width > overviewWidth && dlg.width < storageWidth; },
                "Storage resize did not restart");
            theme.reduceMotionSetting = true;
            duWait(function() { return dlg.width === storageWidth; }, "Reduce Motion did not finish the resize", 100);
            dlg.openTab(0);
            duCheck(dlg.width === overviewWidth, "Reduce Motion should resize immediately");
            theme.reduceMotionSetting = false;
            theme.lowPowerSetting = "on";
            dlg.openTab(5);
            duCheck(dlg.width === storageWidth, "Low Power should expand immediately");
            dlg.openTab(0);
            duCheck(dlg.width === overviewWidth, "Low Power should shrink immediately");
            console.log("DU_TAB_RESIZE_MOTION_PASS");
            dlg.close();
            duWait(function() { return !dlg.visible; }, "Dialog did not close after Overview switch");
            console.log("DU_ITEM_CONTEXT_MENU_PASS");

            // 3. Current-folder background right-click -> Analyze Disk Usage opens same Storage UI.
            duTest.mouseClick(p, p.width - 40, p.height - 40, Qt.RightButton);
            clickMenuEntry(contextMenuLoader.item, qsTr("Analyze Disk Usage"));
            duWait(function() { return propsDialogLoader.item && propsDialogLoader.item.visible; }, "Properties dialog did not open from background Analyze");
            dlg = propsDialogLoader.item;
            duCheck(dlg.tab === 5, "Background Analyze must open Storage (5), got " + dlg.tab);
            duView = duFind(dlg.contentItem, function(n) { return n.hasOwnProperty("activeScanId"); });
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Background folder scan did not finish");
            duCheck(duView.focusData.focus_path === duFixture.root, "Unexpected root focus_path");
            duView.startScan(alphaPath);
            duView.cancelIfRunning();
            duCheck(duView.cancelled && !dlg.dirSizeRequested,
                "Cancelling Analyze should not request a second size scan");
            duView.startScan(alphaPath);
            duView.startScan(duFixture.root);
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Latest scan did not finish");
            duCheck(duView.focusData.focus_path === duFixture.root && !dlg.dirSizeRequested,
                "A stale scan replaced the latest request or triggered a second size scan");
            duCheck(duView.entries.some(function(e) { return e.name === "empty" && e.allocated_bytes === 0; }), "Zero-byte empty folder missing from list");
            duCheck(duView.entries.some(function(e) { return e.name === ".hidden.bin"; }), "Hidden file missing from scan");
            var scanId = duView.activeScanId;
            duCheck(scanId > 0, "Expected positive scanId");
            console.log("DU_BACKGROUND_MENU_PASS");

            // 4. Explicit allocated vs logical metrics displayed; chart folder arc click drills down without rescanning.
            var metrics = duFind(duView, function(n) { return n.objectName === "diskUsageMetricsText"; });
            duCheck(metrics && metrics.text.indexOf("Allocated:") >= 0 && metrics.text.indexOf("Logical:") >= 0, "Missing explicit allocated vs logical metrics");
            var chart = duFind(duView, function(n) { return n.objectName === "diskUsageChart"; });
            duCheck(chart && chart.visible, "Chart canvas missing");
            var centerSize = duFind(chart, function(n) { return n.objectName === "diskUsageCenterSize"; });
            var centerName = duFind(chart, function(n) { return n.objectName === "diskUsageCenterName"; });
            duCheck(centerSize && centerSize.paintedWidth <= centerSize.width && !centerSize.truncated,
                "Chart center cuts off the size");
            duCheck(centerName && centerName.visible && !centerName.truncated && centerName.text === "Research Archive",
                "Chart center does not show the full folder name");
            var alphaSeg = null;
            for (var i = 0; i < chart.segments.length; i++) {
                var s = chart.segments[i];
                if (s.name === "alpha" && s.is_dir && s.depth === 0) {
                    alphaSeg = s;
                    break;
                }
            }
            duCheck(alphaSeg, "alpha segment missing in chart rings");
            var midFrac = (alphaSeg.start_frac + alphaSeg.end_frac) / 2;
            var angle = -Math.PI / 2 + midFrac * Math.PI * 2;
            var r = chart.centerR + (alphaSeg.depth + 0.5) * chart.ringSpan;
            var clickX = chart.cx + Math.cos(angle) * r;
            var clickY = chart.cy + Math.sin(angle) * r;
            theme.lowPowerSetting = "off";
            theme.reduceMotionSetting = false;
            duCheck(theme.animate, "Normal motion is disabled");
            scrollIntoView(chart);
            duTest.mouseMove(chart, clickX, clickY);
            duCheck(chart.highlightedIndex >= 0 && chart.highlight < 1, "Ring was highlighted without a transition");
            duWait(function() { return chart.highlight === 1; }, "Ring hover animation did not finish");
            duTest.mousePress(chart, clickX, clickY, Qt.LeftButton);
            duWait(function() { return chart.highlight > 1; }, "Ring press did not animate");
            duTest.mouseRelease(chart, clickX, clickY, Qt.LeftButton);
            duCheck(chart.opacity < 1, "Normal motion did not animate chart drilldown");
            duWait(function() { return chart.opacity === 1; }, "Chart fade did not finish");
            duWait(function() { return duView.focusData && duView.focusData.focus_path === alphaPath; }, "Chart folder click did not focus alpha");
            duCheck(duView.activeScanId === scanId, "Chart click triggered a rescan");
            duCheck(duView.breadcrumbs.length === 2, "Expected 2 breadcrumbs after drilldown");
            duCheck(duView.entries.some(function(e) { return e.name === "nested"; }), "Focused alpha missing nested folder");

            // Breadcrumb back (click root crumb pill).
            var rootCrumb = duFind(duView, function(n) { return n.objectName === "diskUsageCrumb_0"; });
            duCheck(rootCrumb && rootCrumb.visible, "Root breadcrumb missing");
            scrollIntoView(rootCrumb);
            duTest.mouseClick(rootCrumb, rootCrumb.width / 2, rootCrumb.height / 2, Qt.LeftButton);
            duCheck(chart.opacity < 1, "Normal motion did not animate breadcrumb navigation");
            theme.reduceMotionSetting = true;
            duCheck(!theme.animate && chart.opacity === 1, "Reduce Motion did not stop the active fade");
            duWait(function() { return duView.focusData && duView.focusData.focus_path === duFixture.root; }, "Breadcrumb back did not return to root");
            duCheck(duView.activeScanId === scanId, "Breadcrumb back triggered a rescan");
            scrollIntoView(chart);
            duTest.mouseMove(chart, clickX, clickY);
            duCheck(chart.highlight === 1, "Reduced Motion did not highlight the ring immediately");
            console.log("DU_CHART_DRILLDOWN_AND_BREADCRUMB_PASS");

            scrollIntoView(chart);
            duTest.mouseClick(chart, clickX, clickY, Qt.LeftButton);
            duCheck(duView.focusData.focus_path === alphaPath && chart.opacity === 1,
                "Reduce Motion did not make drilldown immediate");
            theme.lowPowerSetting = "on";
            theme.reduceMotionSetting = false;
            scrollIntoView(chart);
            duTest.mouseClick(chart, chart.cx, chart.cy, Qt.LeftButton);
            duCheck(!theme.animate && duView.focusData.focus_path === duFixture.root && chart.opacity === 1,
                "Low Power did not make returning to the parent immediate");
            console.log("DU_MOTION_MODES_PASS");

            // 5. Keyboard navigation + row click on list: Enter/click drills down, Backspace returns.
            var list = duFind(duView, function(n) { return n.objectName === "diskUsageList"; });
            duCheck(list && list.visible, "Entries list missing");
            var alphaIdx = -1;
            for (var j = 0; j < duView.entries.length; j++) {
                if (duView.entries[j].name === "alpha") {
                    alphaIdx = j;
                    break;
                }
            }
            duCheck(alphaIdx >= 0, "alpha missing from entries list");
            list.positionViewAtIndex(alphaIdx, ListView.Contain);
            duTest.wait(40);
            var alphaRow = duFind(duView, function(n) { return n.objectName === "diskUsageRow_" + alphaIdx; });
            duCheck(alphaRow && alphaRow.visible, "alpha list row missing");
            scrollIntoView(alphaRow);
            duTest.mouseClick(alphaRow, alphaRow.width / 2, alphaRow.height / 2, Qt.LeftButton);
            duWait(function() { return duView.focusData && duView.focusData.focus_path === alphaPath; }, "List row click did not focus alpha");
            duCheck(duView.activeScanId === scanId, "List row click triggered a rescan");
            var backBtn = duFind(duView, function(n) { return n.objectName === "diskUsageBackBtn"; });
            duCheck(backBtn && backBtn.visible, "Back button missing");
            scrollIntoView(backBtn);
            duTest.mouseClick(backBtn, backBtn.width / 2, backBtn.height / 2, Qt.LeftButton);
            duWait(function() { return duView.focusData && duView.focusData.focus_path === duFixture.root; }, "Back button did not return to root");

            list.forceActiveFocus();
            duTest.wait(40);
            while (list.currentIndex < alphaIdx)
                duTest.keyClick(Qt.Key_Down);
            while (list.currentIndex > alphaIdx)
                duTest.keyClick(Qt.Key_Up);
            duTest.keyClick(Qt.Key_Return);
            duWait(function() { return duView.focusData && duView.focusData.focus_path === alphaPath; }, "Keyboard Return did not focus alpha");
            duTest.keyClick(Qt.Key_Backspace);
            duWait(function() { return duView.focusData && duView.focusData.focus_path === duFixture.root; }, "Keyboard Backspace did not go back");
            console.log("DU_KEYBOARD_LIST_PASS");

            // 6. Small dialog bounds & Rescan + Escape close cancels/resets cleanly.
            window.width = 520;
            window.height = 440;
            duTest.wait(120);
            duCheck(dlg.width <= window.width, "Dialog width exceeds small window: " + dlg.width + " > " + window.width);
            duCheck(dlg.height <= window.height, "Dialog height exceeds small window: " + dlg.height + " > " + window.height);
            duCheck(duView.width <= dlg.contentItem.width, "DiskUsageView overflows dialog content width");
            duView.startScan(duFixture.longFolder);
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Long-name fixture did not finish");
            var fullName = duFind(duView, function(n) { return n.objectName === "diskUsageFullCenterName"; });
            duCheck(fullName && fullName.visible && !fullName.truncated && fullName.text === duView.focusData.focus_name,
                "Long folder name did not wrap below the chart");
            var rescanBtn = duFind(duView, function(n) { return n.objectName === "diskUsageRescanBtn"; });
            duCheck(rescanBtn && rescanBtn.visible, "Rescan button missing");
            scrollIntoView(rescanBtn);
            duTest.mouseClick(rescanBtn, rescanBtn.width / 2, rescanBtn.height / 2, Qt.LeftButton);
            duTest.keyClick(Qt.Key_Escape);
            duWait(function() { return !dlg.visible; }, "Escape did not close dialog");
            duCheck(!duView.scanning && duView.activeScanId === 0, "Close did not cancel/reset disk usage state");
            console.log("DU_SMALL_BOUNDS_AND_CLOSE_PASS");

            // 7. Mounted local drive context menu route (disposable fixture mount point).
            window.width = 1080;
            window.height = 760;
            window.pcOpened = true;
            duWait(function() { return window.pcView !== null; }, "PCView did not load");
            var syntheticMount = {
                name: "FixtureDrive",
                device: "/dev/loop99",
                mount_point: duFixture.root,
                is_mounted: true,
                mounted: true,
                is_external: false,
                provider: "block"
            };
            window.pcView.openDriveMenu(syntheticMount, 240, 200);
            var pcMenuLoader = duFind(window.pcView, function(n) { return n.item && n.item.model && n.item.openAt && n.item.visible; });
            var pcMenu = pcMenuLoader ? pcMenuLoader.item : null;
            duCheck(pcMenu, "PCView drive menu did not open");
            clickMenuEntry(pcMenu, qsTr("Analyze Disk Usage"));
            duWait(function() { return propsDialogLoader.item && propsDialogLoader.item.visible; }, "Properties did not open from drive menu");
            dlg = propsDialogLoader.item;
            duCheck(dlg.tab === 5, "Drive menu Analyze must open Storage (5)");
            duView = duFind(dlg.contentItem, function(n) { return n.hasOwnProperty("activeScanId"); });
            duWait(function() { return !duView.scanning && duView.hasResult; }, "Drive menu scan did not finish");
            duCheck(duView.focusData.focus_path === duFixture.root, "Drive menu scanned wrong target");
            dlg.close();
            console.log("DU_DRIVE_MENU_PASS");

            console.log("ALL_DISK_USAGE_UI_PASS");
            Qt.quit();
        } catch (err) {
            console.error("DISK_USAGE_UI_FAIL", err);
            Qt.quit();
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=ROOT / "target" / "debug" / "loaf")
    parser.add_argument("--log", type=Path)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="loaf-disk-usage-ui-") as directory:
        sandbox = Path(directory)
        fixture = sandbox / "Research Archive"
        alpha = fixture / "alpha"
        nested = alpha / "nested"
        beta = fixture / "beta"
        empty = fixture / "empty"
        nested.mkdir(parents=True)
        beta.mkdir(parents=True)
        empty.mkdir(parents=True)

        big_file = alpha / "sub_big.bin"
        big_file.write_bytes(b"a" * (256 * 1024))
        (nested / "deep.bin").write_bytes(b"d" * (128 * 1024))
        (beta / "small.bin").write_bytes(b"b" * (32 * 1024))
        (fixture / ".hidden.bin").write_bytes(b"h" * (8 * 1024))
        os.link(big_file, fixture / "hardlink.bin")
        (fixture / "loop").symlink_to(fixture)

        long_folder = sandbox / ("Full folder name that cannot fit inside the chart " * 4).strip()
        long_folder.mkdir()
        injected = "property var duFixture: (" + json.dumps({
            "root": str(fixture), "longFolder": str(long_folder),
        }) + ")\n" + QML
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
        proc = subprocess.Popen(
            [str(args.binary), "--new-window", "--verbose", str(fixture)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        try:
            output, _ = proc.communicate(timeout=25)
        except subprocess.TimeoutExpired as exc:
            proc.kill()
            partial, _ = proc.communicate()
            head = exc.stdout.decode(errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
            tail = partial.decode(errors="replace") if isinstance(partial, bytes) else (partial or "")
            output = head + tail
            if args.log:
                args.log.parent.mkdir(parents=True, exist_ok=True)
                args.log.write_text(output, encoding="utf-8")
            print(output[-3000:])
            raise AssertionError("UI test timed out") from exc
        if args.log:
            args.log.parent.mkdir(parents=True, exist_ok=True)
            args.log.write_text(output, encoding="utf-8")
        print(output)
        assert proc.returncode == 0 and "ALL_DISK_USAGE_UI_PASS" in output, output[-2500:]
        assert not any(
            err in output
            for err in ("DISK_USAGE_UI_FAIL", "Binding loop detected", "ReferenceError:", "TypeError:")
        ), output[-2500:]
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
