#!/usr/bin/env python3
"""Drive the search box and path bar of the real window with key presses.

Build first with cargo build. Requires QtTest QML.
"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


QML = r"""
TestCase { id: keys; when: false }
Timer {
    interval: 400
    running: true
    onTriggered: {
        var root = __ROOT__;
        function check(ok, message) { if (!ok) throw new Error(message); }
        function same(got, want, message) {
            check(JSON.stringify(got) === JSON.stringify(want),
                message + ": got " + JSON.stringify(got) + ", want " + JSON.stringify(want));
        }
        function until(test, message) {
            for (var i = 0; i < 60; ++i) {
                if (test()) return;
                keys.wait(50);
            }
            throw new Error("Never happened: " + message + " (box '" + searchInput.text + "', scope " + searchScope
                + ", path " + engine.current_path + ", kind " + engine.location_kind + ", items " + names() + ")");
        }
        function names() {
            var out = [];
            for (var i = 0; i < engine.item_count; ++i)
                out.push(engine.path_at(i).substring(root.length + 1));
            return out;
        }
        function type(text) { for (var i = 0; i < text.length; ++i) keys.keyClick(text[i]); }
        function selected() { return activePane.selectedPaths().map(function(p) { return p.substring(root.length + 1); }); }
        function go(path) {
            stopEditingPath();
            engine.set_path(path);
            until(function() { return engine.current_path === path && engine.location_kind === "dir" && !engine.loading; }, "open " + path);
        }
        var step = "";
        try {
            window.requestActivate();
            until(function() { return engine.current_path === root && engine.item_count === 6; }, "start folder");
            globalKeyHandler.forceActiveFocus();

            step = "typing filters, best match selected";
            type("rep");
            until(function() { return engine.item_count === 2; }, "filtered");
            check(searchInput.activeFocus, "typing goes to the box");
            same(selected(), ["reports"], "first match");

            step = "words and accents";
            keys.keyClick(Qt.Key_Escape);
            until(function() { return engine.item_count === 6; }, "unfiltered");
            same(selected(), ["reports"], "Escape keeps the match selected");
            check(globalKeyHandler.activeFocus, "Escape leaves the box");
            keys.keyClick(Qt.Key_Escape);
            same(selected(), [], "second Escape clears the selection");
            type("odev");
            until(function() { return engine.item_count === 1; }, "accents");
            same(names(), ["Ödev"], "accents");

            step = "typing again continues the text";
            globalKeyHandler.forceActiveFocus();
            type("x");
            same(searchInput.text, "odevx", "appended");
            globalKeyHandler.forceActiveFocus();
            keys.keyClick(Qt.Key_Backspace);
            same(searchInput.text, "odev", "Backspace edits");
            keys.keyClick(Qt.Key_Escape);

            step = "Back closes the filter first";
            go(root + "/reports");
            type("a");
            goBack();
            same([engine.current_path, engine.filter_text], [root + "/reports", ""], "filter closed");
            goBack();
            until(function() { return engine.current_path === root; }, "then history");

            step = "subfolders, nearest first";
            until(function() { return !engine.loading; }, "loaded");
            setSearchScope("folder");
            type("report");
            until(function() { return engine.is_searching_everywhere && !engine.searching && engine.item_count === 4; }, "results");
            same(names(), ["reports", "my report.txt", "a/report old.txt", "a/b/report.txt"], "order");
            same(selected(), ["reports"], "best match selected");

            step = "Enter opens, Back returns to the results";
            keys.keyClick(Qt.Key_Return);
            until(function() { return engine.location_kind === "dir" && engine.current_path === root + "/reports"; }, "opened");
            same(searchInput.text, "", "box cleared");
            check(!searchInput.activeFocus, "files have the focus");
            goBack();
            until(function() { return engine.is_searching_everywhere && engine.item_count === 4; }, "results again");
            keys.wait(50);
            same(searchInput.text, "report", "box shows the search again");
            check(engine.can_go_forward, "forward to the opened folder");

            step = "a tab keeps its search";
            newTab(root + "/a");
            until(function() { return engine.current_path === root + "/a" && !engine.loading; }, "new tab");
            keys.wait(50);
            same(searchInput.text, "", "new tab has none");
            switchTab(0);
            until(function() { return engine.is_searching_everywhere && engine.item_count === 4; }, "search back");
            keys.wait(50);
            same(searchInput.text, "report", "box follows");

            step = "Escape returns to the folder";
            focusSearch();
            keys.keyClick(Qt.Key_Escape);
            until(function() { return engine.current_path === root && engine.item_count === 6 && !engine.loading; }, "folder");
            keys.wait(50);
            check(!engine.is_searching_everywhere, "search closed");

            step = "files only reaches subfolders, without text";
            searchType = "files";
            criteriaChanged();
            until(function() { return engine.is_searching_everywhere && !engine.searching && engine.item_count === 5; }, "criteria alone");
            leaveSearch();
            same(searchType, "any", "criteria are for one search");
            theme.searchSubfolders = false;
            until(function() { return engine.item_count === 6 && !engine.loading; }, "folder again");

            step = "split panes keep their own search";
            globalKeyHandler.forceActiveFocus();
            type("rep");
            toggleSplit();
            until(function() { return pane1Loader.item && pane1Loader.item.engine.item_count > 0; }, "second pane");
            setActivePane(pane1Loader.item);
            keys.wait(50);
            same(searchInput.text, "", "other pane has none");
            setActivePane(pane0);
            keys.wait(50);
            same([searchInput.text, pane0.engine.item_count], ["rep", 2], "first pane's is back");
            leaveSearch();
            toggleSplit();

            step = "slash and tilde start a path";
            globalKeyHandler.forceActiveFocus();
            keys.keyClick("/");
            same([isEditingPath, pathInput.typedText], [true, "/"], "slash");
            keys.keyClick(Qt.Key_Escape);
            check(!isEditingPath && globalKeyHandler.activeFocus, "Escape");
            keys.keyClick("~");
            same([isEditingPath, pathInput.typedText], [true, "~/"], "tilde");
            keys.keyClick(Qt.Key_Escape);

            step = "completion while typing a relative path";
            startEditingPath();
            pathInput.text = "";
            type("a/b");
            until(function() { return pathInput.text === "a/b/"; }, "filled in, got " + pathInput.text);
            same(pathInput.selectedText, "/", "the rest is selected");
            keys.keyClick(Qt.Key_Backspace);
            keys.wait(200);
            same(pathInput.text, "a/b", "Backspace is not undone");
            keys.keyClick(Qt.Key_Tab);
            until(function() { return pathInput.text === "a/b/"; }, "Tab");
            until(function() { return completions.items.length === 1 && completions.items[0].name === "report.txt"; }, "lists the folder");
            keys.keyClick(Qt.Key_Down);
            keys.keyClick(Qt.Key_Return);
            until(function() { return engine.current_path === root + "/a/b" && !engine.loading; }, "file's folder");
            until(function() { return selected().length === 1; }, "a typed file is selected");
            same(selected(), ["a/b/report.txt"], "a typed file is selected");

            step = "a typo keeps the text";
            startEditingPath();
            pathInput.text = "/no/such/folder";
            keys.keyClick(Qt.Key_Return);
            same([isEditingPath, pathInput.text], [true, "/no/such/folder"], "still editing");
            keys.keyClick(Qt.Key_Escape);

            step = "crumbs";
            same(breadcrumbs.currentCrumb, breadcrumbs.count - 1, "current is last");
            var tabs0 = tabs.length;
            openBackgroundTab(root);
            same([tabs.length, engine.current_path], [tabs0 + 1, root + "/a/b"], "tab opened behind");

            step = "search menu: keyboard";
            go(root);
            focusSearch();
            type("rep");
            searchSettingsBtn.clicked();
            until(function() { return searchMenuOpen && searchSettingsMenuLoader.item.opened; }, "menu open");
            var menu = searchSettingsMenuLoader.item;
            function press(key, times) { for (var i = 0; i < (times || 1); ++i) keys.keyClick(key); }
            function rowText() { return menu.highlightIndex < 0 ? "" : menu.model[menu.highlightIndex].text; }
            press(Qt.Key_Tab);
            check(menu.headerActive, "Tab starts at the scope");
            press(Qt.Key_Right);
            same([searchScope, searchMenuOpen], ["folder", true], "Right picks the next scope");
            press(Qt.Key_Left);
            same(searchScope, "filter", "Left goes back");
            press(Qt.Key_Down);
            same(rowText(), "Search File Contents", "first row");
            var contents = theme.searchContents;
            press(Qt.Key_Space);
            same([theme.searchContents, searchMenuOpen], [!contents, true], "Space switches and stays");
            press(Qt.Key_Return);
            same([theme.searchContents, searchMenuOpen], [contents, true], "so does Enter");
            press(Qt.Key_Down);
            press(Qt.Key_Right);
            until(function() { return menu.currentSubmenu && menu.currentSubmenu.opened; }, "type submenu");
            press(Qt.Key_Down, 2);
            press(Qt.Key_Return);
            same(searchType, "files", "type picked");
            press(Qt.Key_Left);
            until(function() { return !menu.currentSubmenu.visible; }, "submenu closed");
            same([searchMenuOpen, rowText()], [true, "Type"], "back on its row");
            press(Qt.Key_Down);
            type("1K");
            press(Qt.Key_Tab);
            type("2M");
            press(Qt.Key_Down);
            type("2020-01-01");
            press(Qt.Key_Tab);
            type("2030-01-01");
            same([searchMinSize, searchMaxSize, searchAfter, searchBefore], ["1K", "2M", "2020-01-01", "2030-01-01"], "fields");
            check(hasAdvancedCriteria(), "the dot is on");
            press(Qt.Key_Backtab);
            same(rowText(), "Modified After", "Shift+Tab goes back");
            press(Qt.Key_Down, 2);
            press(Qt.Key_Space);
            press(Qt.Key_Down);
            press(Qt.Key_Space);
            same([searchCaseSensitive, searchRegex], [true, true], "switches");
            press(Qt.Key_Escape);
            until(function() { return !searchMenuOpen; }, "Escape closes");
            until(function() { return searchInput.activeFocus; }, "focus is back in the box");
            same(searchInput.text, "rep", "text is kept");

            step = "search menu: reset, and Enter in a field";
            leaveSearch();
            check(!hasAdvancedCriteria(), "reset after the search");
            searchSettingsBtn.clicked();
            until(function() { return searchSettingsMenuLoader.item.opened; }, "open again");
            menu = searchSettingsMenuLoader.item;
            press(Qt.Key_Down, 4);
            same([rowText(), window.activeFocusItem.text], ["Min Size", ""], "field is empty again");
            press(Qt.Key_Up, 4);
            same(rowText(), "Saved Searches", "Up wraps and skips Save Search without text");
            press(Qt.Key_Tab, 4);
            same(rowText(), "Min Size", "and Tab wraps back");
            press(Qt.Key_Return);
            until(function() { return !searchMenuOpen && searchInput.activeFocus; }, "Enter in a field closes");
            leaveSearch();

            step = "search menu: small window";
            var oldSize = [window.width, window.height];
            window.width = 640; window.height = 420;
            keys.wait(500);
            searchSettingsBtn.clicked();
            until(function() { return searchSettingsMenuLoader.item.opened; }, "open while small");
            keys.wait(400);
            menu = searchSettingsMenuLoader.item;
            check(menu.x >= 0 && menu.y >= 0 && menu.x + menu.width <= window.width && menu.y + menu.height <= window.height,
                "fits: " + [menu.x, menu.y, menu.width, menu.height]);
            press(Qt.Key_Up);
            same(rowText(), "Saved Searches", "last row is reachable");
            press(Qt.Key_Escape);
            until(function() { return !searchMenuOpen; }, "closed");
            window.width = oldSize[0]; window.height = oldSize[1];
            leaveSearch();
            keys.wait(300);

            step = "settings: wait for every section to be built";
            var all = {};
            openSettings();
            keys.wait(3500);
            until(function() { return settingsLoader.item && settingsLoader.item.loadedTabs[10] && settingsLoader.item.allCounted; }, "settings built");
            var view = settingsLoader.item;
            // What the user can really see of the settings: named rows with a height.
            function rows() {
                var out = [];
                (function walk(item) {
                    if (!item.visible) return;
                    if (item.control !== undefined && item.title && item.height > 10) out.push(item.title);
                    for (var i = 0; i < item.children.length; ++i) walk(item.children[i]);
                })(view);
                return out;
            }
            function find(item, test) {
                if (!item.visible) return null;
                if (test(item)) return item;
                for (var i = 0; i < item.children.length; ++i) {
                    var hit = find(item.children[i], test);
                    if (hit) return hit;
                }
                return null;
            }
            function empty() { return find(view, function(i) { return i.objectName === "settingsNoResults"; }); }
            function search(text) { focusSearch(); searchInput.text = ""; type(text); }
            function click(item) { keys.mouseClick(item, item.width / 2, item.height / 2); }
            // The rail comes before the page, so its label is found first.
            function railClick(index) {
                var name = view.allTabsModel.filter(function(t) { return t.index === index; })[0].name;
                click(find(view, function(i) { return i.text === name; }));
            }
            function section(index, message) {
                until(function() { return JSON.stringify(rows()) === JSON.stringify(all[index]); }, message + ": " + rows().length + " of " + all[index].length + " rows");
                same([settingsTab, view.activeTab, !!empty()], [index, index, false], message);
            }
            [0, 1, 3, 5].forEach(function(index) {
                settingsTab = index;
                keys.wait(400);
                all[index] = rows();
                check(all[index].length > 1, "section " + index + " has rows");
            });

            step = "settings: no match fills the page";
            settingsTab = 3;
            search("zzzq");
            until(empty, "empty state");
            keys.wait(300);
            var none = empty();
            check(Math.abs(none.x + none.width / 2 - none.parent.width / 2) < 2
                && Math.abs(none.y + none.height / 2 - none.parent.height / 2) < 2, "centred");
            check(none.parent.width > view.width / 2 && none.parent.height === view.height, "page keeps its size");
            same(rows(), [], "nothing else listed");

            step = "settings: every way to clear brings the section back";
            for (var n = 0; n < 4; ++n) keys.keyClick(Qt.Key_Backspace);
            section(3, "Backspace");
            search("zzzq"); until(empty, "empty again");
            keys.keyClick(Qt.Key_Escape);
            section(3, "Escape");
            search("zzzq"); until(empty, "empty again");
            click(find(searchRow, function(i) { return i.accessibleName === qsTr("Clear search"); }));
            section(3, "clear button in the box");
            search("zzzq"); until(empty, "empty again");
            click(find(empty(), function(i) { return i.text === qsTr("Clear search") && i.variant !== undefined; }));
            section(3, "clear button on the page");

            step = "settings: match, no match, match";
            search("contrast");
            until(function() { return rows().length > 0 && view.totalMatches > 0; }, "match");
            keys.wait(300);
            var hits = rows();
            type("zz"); until(empty, "no match");
            keys.keyClick(Qt.Key_Backspace); keys.keyClick(Qt.Key_Backspace);
            until(function() { return JSON.stringify(rows()) === JSON.stringify(hits); }, "same matches again");
            check(!empty(), "no empty state next to matches");

            step = "settings: switching sections";
            railClick(5);
            section(5, "section picked during a search");
            same(searchInput.text, "", "which ends it");
            railClick(1);
            section(1, "section picked afterwards");
            search("zzzq"); until(empty, "search still works after that");
            railClick(0);
            section(0, "section picked from the empty state");
            search("syncthing"); until(function() { return view.totalMatches > 0; }, "sync is counted");
            check(!empty(), "no empty state next to sync");
            keys.keyClick(Qt.Key_Escape);

            step = "settings: leaving during a search";
            railClick(3);
            search("zzzq"); until(empty, "empty");
            showFiles();
            keys.wait(300);
            same([searchInput.text, engine.filter_text], ["", ""], "files are not filtered by it");
            openSettings();
            section(3, "back in settings");

            step = "settings: narrow window";
            window.width = 620;
            keys.wait(500);
            focusSearch();
            keys.wait(500);
            check(curChip.x + curChip.width <= placeCrumbs.width + 1, "the section's name stays inside the bar");
            globalKeyHandler.forceActiveFocus();
            all[3] = rows();
            search("a search that is much too long to fit on one line zzzq"); until(empty, "empty");
            keys.wait(300);
            none = empty();
            check(none.x >= 0 && none.width <= none.parent.width, "fits");
            keys.keyClick(Qt.Key_Escape);
            section(3, "cleared while narrow");

            console.log("SEARCH_AND_PATH_PASS");
        } catch (error) {
            console.error("SEARCH_AND_PATH_FAILURE [" + step + "]", error);
        }
        window.close();
        Qt.quit();
    }
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parent.parent
    binary = (args.binary or repo / "target/debug/loaf").resolve()

    with tempfile.TemporaryDirectory(prefix="loaf-search-path-") as directory:
        sandbox = Path(directory)
        root = sandbox / "files"
        for folder in ("a/b", "reports", "Ödev", "music"):
            (root / folder).mkdir(parents=True)
        for name in ("my report.txt", "photo.jpg", "a/report old.txt", "a/b/report.txt", "music/song.ogg"):
            (root / name).write_text("x")
        qml = sandbox / "qml"
        qml.mkdir()
        for entry in (repo / "qml").iterdir():
            if entry.name != "main.qml":
                (qml / entry.name).symlink_to(entry)
        source = (repo / "qml/main.qml").read_text().replace("import app.loaf",
            # The module also holds the QML built into the binary; the later
            # import makes the files on disk win.
            'import app.loaf\nimport "."\nimport QtTest', 1)
        # The offscreen platform has Windows keys, where this is also Backspace
        # and so clashes with Loaf's own Backspace.
        source = source.replace(", StandardKey.Back]", "]", 1)
        test = QML.replace("__ROOT__", json.dumps(str(root)))
        (qml / "main.qml").write_text(source.rsplit("}", 1)[0] + test + "}\n")

        env = os.environ.copy()
        env.pop("QT_LOGGING_RULES", None)
        env.update(
            HOME=str(sandbox / "home"),
            LOAF_QML=str(qml / "main.qml"),
            QT_QPA_PLATFORM="offscreen",
            QT_QUICK_BACKEND="software",
            QT_QUICK_CONTROLS_STYLE="Basic",
            QT_FORCE_STDERR_LOGGING="1",
        )
        for key in ("HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            path = sandbox / key.lower()
            path.mkdir(exist_ok=True)
            env[key] = str(path)
        # The user's own session, with its running Loaf, stays out of this.
        env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/dev/null"
        command = [str(binary), "--new-window", str(root)]
        result = subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
        output = result.stdout.decode(errors="replace")
        bad = ("SEARCH_AND_PATH_FAILURE", "Binding loop detected", "ReferenceError:", "TypeError:")
        assert "SEARCH_AND_PATH_PASS" in output and not any(word in output for word in bad), output
    print("Search box and path bar OK")


if __name__ == "__main__":
    main()
