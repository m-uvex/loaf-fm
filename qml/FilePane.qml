import QtQuick
import M3Shapes
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf
import "components"

// One file view (grid + list) bound to its own LoafEngine model. Used for
// every tab and for both sides of the split view.
//
// Selection is kept by *path* (not row number) so it survives rows being
// inserted or removed while the folder changes on disk.
Item {
    id: pane

    property alias engine: paneEngine
    property alias gridView: gridView
    property alias groupedListView: groupedListView
    property alias listView: listView
    property alias groupedBgMouse: groupedBgMouse
    property alias listBgMouse: listBgMouse
    property bool isActive: true
    property bool showHeader: true
    // Portal picker behavior: folders navigate, files are handed to the
    // picker through filePicked, and selection stays single when the
    // requesting app did not ask for multiple files.
    property bool pickerMode: false
    property bool pickerMultiple: false

    // { "/abs/path": true }
    property var selection: ({})
    readonly property int selectedCount: Object.keys(selection).length
    property string anchorPath: ""
    property string cursorPath: ""
    // Path whose name is being edited inline ("" = none).
    property string renamingPath: ""
    // Selected after the next load (new folder, pasted items, ...).
    property var pendingSelect: []
    property bool pendingRename: false

    signal activated()
    signal filePicked(string path)

    LoafEngine {
        id: paneEngine
        onCurrent_pathChanged: {
            if (typeof nativeBridge !== "undefined" && nativeBridge && "cancelScrollAnimation" in nativeBridge)
                nativeBridge.cancelScrollAnimation();
            pane.clearSelection();
            pane.renamingPath = "";
            // Pending selections belong to the folder they were made for.
            pane.pendingSelect = [];
            pane.pendingRename = false;
            if (theme.animate)
                enterAnim.restart();
        }
        onLoaded: pane.afterLoad()
        // Filtering and hidden-file toggles hide rows without a reload:
        // hidden items must not stay selected (Delete would hit them).
        onFilter_textChanged: { Qt.callLater(pane.trimSelection); Qt.callLater(pane.rebuildBookshelfOthers); }
        onShow_hiddenChanged: Qt.callLater(pane.trimSelection)
        onSort_byChanged: pane.updateVisualRows()
        onItem_countChanged: { pane.updateVisualRows(); Qt.callLater(pane.rebuildBookshelfOthers); }
        onModelReset: pane.updateVisualRows()
        onLayoutChanged: pane.updateVisualRows()
        onView_modeChanged: { pane.updateVisualRows(); if (paneEngine.view_mode === "bookshelf") { pane.reloadBookshelf(); paneEngine.refresh_bookshelf_metadata(); } }
        onGroup_byChanged: pane.updateVisualRows()
        onGroup_ascendingChanged: pane.updateVisualRows()
        onSort_ascendingChanged: pane.updateVisualRows()
        onRowsInserted: pane.updateVisualRows()
        onRowsRemoved: pane.updateVisualRows()
        onDataChanged: pane.updateVisualRows()
        onBookshelf_changed: pane.reloadBookshelf()
    }

    property int groupedVisualRevision: 0

    property var groupedRows: []
    property var groupedGroupTops: []
    property var groupedFileToVisual: []

    property var bookshelfData: ({ shelves: [], shelved: [] })
    property bool bookshelfLoading: false
    property var bookshelfOthers: []
    property string bookshelfArt: theme.readSetting("bookshelfArt") === "icon" ? "icon" : "cover"
    onBookshelfArtChanged: {
        theme.writeSetting("bookshelfArt", bookshelfArt);
        if (bookshelfArt === "cover" && paneEngine.view_mode === "bookshelf")
            paneEngine.refresh_bookshelf_metadata();
    }
    property var gameInfo: ({ is_game: false, execs: [] })
    readonly property bool showGameCarousel: !isBookshelf() && gameInfo.is_game === true && (gameInfo.execs || []).length > 0

    function reloadBookshelf() {
        if (paneEngine.view_mode !== "bookshelf")
            return;
        bookshelfLoading = true;
        try {
            bookshelfData = JSON.parse(paneEngine.bookshelf_json());
        } catch (e) {
            bookshelfData = { shelves: [], shelved: [] };
        }
        bookshelfLoading = false;
        rebuildBookshelfOthers();
    }

    // Everything in the folder the shelves don't hold, as real model rows.
    function rebuildBookshelfOthers() {
        if (paneEngine.view_mode !== "bookshelf") {
            bookshelfOthers = [];
            return;
        }
        var shelved = {};
        (bookshelfData.shelved || []).forEach(function (p) { shelved[p] = true; });
        var rows = [];
        try {
            rows = JSON.parse(paneEngine.items_json_slice(0, paneEngine.item_count));
        } catch (e) {
            rows = [];
        }
        bookshelfOthers = rows.filter(function (r) { return !shelved[r.path]; });
    }

    function reloadGameInfo() {
        if (paneEngine.location_kind !== "dir" || !paneEngine.is_game_location()) {
            gameInfo = { is_game: false, execs: [] };
            return;
        }
        try {
            gameInfo = JSON.parse(paneEngine.game_info_json());
        } catch (e) {
            gameInfo = { is_game: false, execs: [] };
        }
    }

    property var columnWidths: pane.loadColumnWidths()

    function defaultColumnWidth(key) {
        if (key === "modified")
            return 150;
        if (key === "type")
            return 100;
        if (key === "size")
            return 80;
        return 120;
    }

    function loadColumnWidths() {
        var base = { "modified": 150, "type": 100, "size": 80 };
        if (typeof core === "undefined" || !core)
            return base;
        try {
            var raw = core.get_setting("listColumnWidths");
            if (raw && raw.length > 0) {
                var parsed = JSON.parse(raw);
                if (parsed && typeof parsed === "object") {
                    for (var k in parsed) {
                        var n = Number(parsed[k]);
                        if (n >= 56 && n <= 480)
                            base[k] = Math.round(n);
                    }
                }
            }
        } catch (e) {}
        return base;
    }

    function colWidth(key) {
        var v = pane.columnWidths && Number(pane.columnWidths[key]);
        return (v && v >= 56) ? v : pane.defaultColumnWidth(key);
    }

    function setColWidth(key, w, persist) {
        var clamped = Math.max(56, Math.min(480, Math.round(w)));
        var copy = Object.assign({}, pane.columnWidths);
        copy[key] = clamped;
        pane.columnWidths = copy;
        if (persist && typeof core !== "undefined" && core)
            core.set_setting("listColumnWidths", JSON.stringify(copy));
    }

    function resetColWidth(key) {
        pane.setColWidth(key, pane.defaultColumnWidth(key), true);
    }

    function isBookshelf() {
        return paneEngine.view_mode === "bookshelf";
    }

    function isGroupedGrid() {
        return !isList() && !isBookshelf() && paneEngine.group_by !== "none";
    }

    onWidthChanged: updateVisualRows()
    onCellWChanged: updateVisualRows()
    onCellHChanged: updateVisualRows()

    Timer {
        id: midnightTimer
        interval: 15000
        repeat: true
        running: true
        property string lastDateKey: Qt.formatDate(new Date(), "yyyy-MM-dd")
        onTriggered: {
            var key = Qt.formatDate(new Date(), "yyyy-MM-dd");
            if (key !== lastDateKey) {
                if (paneEngine.group_by === "modified" || paneEngine.sort_by === "modified") {
                    paneEngine.set_sort(paneEngine.sort_by, paneEngine.sort_ascending);
                }
            }
            lastDateKey = key;
        }
    }

    function updateVisualRows() {
        if (!isGroupedGrid()) {
            groupedRows = [];
            groupedGroupTops = [];
            groupedFileToVisual = [];
            return;
        }
        var groupsJson = paneEngine.groups_json();
        var groups = [];
        try { groups = JSON.parse(groupsJson); } catch (e) { groups = []; }
        var c = cols();
        var rows = [];
        var groupTops = [];
        var currentY = 0;
        var fileToVisual = [];
        for (var g = 0; g < groups.length; ++g) {
            var grp = groups[g];
            groupTops.push(currentY);
            rows.push({
                isHeader: true,
                title: grp.title,
                groupIndex: g,
                y: currentY,
                height: 28
            });
            currentY += 28;
            var count = grp.count;
            var start = grp.start;
            for (var offset = 0; offset < count; offset += c) {
                var rowCardCount = Math.min(c, count - offset);
                var visualRowIndex = rows.length;
                rows.push({
                    isHeader: false,
                    groupIndex: g,
                    startIndex: start + offset,
                    count: rowCardCount,
                    y: currentY,
                    height: cellH
                });
                for (var ci = 0; ci < rowCardCount; ++ci) {
                    fileToVisual[start + offset + ci] = {
                        visualRow: visualRowIndex,
                        groupIndex: g,
                        col: ci
                    };
                }
                currentY += cellH;
            }
        }
        groupedGroupTops = groupTops;
        groupedFileToVisual = fileToVisual;
        groupedRows = rows;
        groupedVisualRevision++;
    }

    // Apply right away when the items are already listed (the watcher may
    // have reloaded before the operation reported back).
    onPendingSelectChanged: if (pendingSelect.length > 0 && !paneEngine.loading) Qt.callLater(afterLoad)

    function trimSelection() {
        if (selectedCount === 0)
            return;
        var kept = JSON.parse(paneEngine.filter_existing(JSON.stringify(Object.keys(selection))));
        if (kept.length !== selectedCount) {
            var s = {};
            for (var j = 0; j < kept.length; ++j)
                s[kept[j]] = true;
            selection = s;
            if (!s[cursorPath])
                cursorPath = kept.length > 0 ? kept[kept.length - 1] : "";
            if (!s[anchorPath])
                anchorPath = kept.length > 0 ? kept[0] : "";
        }
    }

    function afterLoad() {
        reloadGameInfo();
        if (paneEngine.view_mode === "bookshelf") {
            reloadBookshelf();
            paneEngine.refresh_bookshelf_metadata();
        }
        if (pendingSelect.length > 0) {
            var sel = {};
            var first = "";
            for (var i = 0; i < pendingSelect.length; ++i) {
                if (paneEngine.row_of(pendingSelect[i]) >= 0) {
                    sel[pendingSelect[i]] = true;
                    if (!first)
                        first = pendingSelect[i];
                }
            }
            if (first) {
                selection = sel;
                anchorPath = first;
                cursorPath = first;
                ensureVisible(paneEngine.row_of(first));
                if (pendingRename) {
                    var target = first;
                    Qt.callLater(function() { pane.renamingPath = target; });
                }
                pendingSelect = [];
                pendingRename = false;
            }
        } else {
            // Drop paths that vanished (deleted / renamed elsewhere).
            trimSelection();
        }
    }

    function selectedPaths() {
        return Object.keys(selection);
    }

    function selectedItems() {
        var out = [];
        var paths = selectedPaths();
        for (var i = 0; i < paths.length; ++i) {
            var row = paneEngine.row_of(paths[i]);
            if (row >= 0)
                out.push(JSON.parse(paneEngine.item_json(row)));
        }
        return out;
    }

    function clearSelection() {
        selection = {};
        anchorPath = "";
        cursorPath = "";
    }

    function selectPaths(paths) {
        var s = {};
        for (var i = 0; i < paths.length; ++i)
            s[paths[i]] = true;
        selection = s;
        if (paths.length > 0) {
            anchorPath = paths[0];
            cursorPath = paths[paths.length - 1];
        }
    }

    function selectAll() {
        selectPaths(JSON.parse(paneEngine.paths_in_range(0, paneEngine.item_count - 1)));
    }

    function invertSelection() {
        var all = JSON.parse(paneEngine.paths_in_range(0, paneEngine.item_count - 1));
        var s = {};
        for (var i = 0; i < all.length; ++i) {
            if (!selection[all[i]])
                s[all[i]] = true;
        }
        selection = s;
    }

    function selectPattern(pattern) {
        var rows = JSON.parse(paneEngine.rows_matching(pattern));
        var s = {};
        for (var i = 0; i < rows.length; ++i)
            s[paneEngine.path_at(rows[i])] = true;
        selection = s;
    }

    function cols() {
        return isList() ? 1 : Math.max(1, Math.floor(gridView.width / gridView.cellWidth));
    }

    function isList() {
        return paneEngine.view_mode === "list";
    }

    // Grid shift-selection is rectangular (the item directly underneath),
    // list shift-selection is a contiguous range.
    function rangeSelect(fromRow, toRow) {
        if (isList()) {
            var paths = JSON.parse(paneEngine.paths_in_range(fromRow, toRow));
            var s = {};
            for (var i = 0; i < paths.length; ++i)
                s[paths[i]] = true;
            return s;
        }
        if (isGroupedGrid()) {
            var m1 = groupedFileToVisual[fromRow];
            var m2 = groupedFileToVisual[toRow];
            if (m1 && m2 && m1.groupIndex === m2.groupIndex) {
                var grp = JSON.parse(paneEngine.groups_json())[m1.groupIndex];
                var c = cols();
                var r1 = Math.floor((fromRow - grp.start) / c), r2 = Math.floor((toRow - grp.start) / c);
                var c1 = (fromRow - grp.start) % c, c2 = (toRow - grp.start) % c;
                var out = {};
                for (var r = Math.min(r1, r2); r <= Math.max(r1, r2); ++r) {
                    for (var cc = Math.min(c1, c2); cc <= Math.max(c1, c2); ++cc) {
                        var idx = grp.start + r * c + cc;
                        if (idx < grp.start + grp.count && idx < paneEngine.item_count)
                            out[paneEngine.path_at(idx)] = true;
                    }
                }
                return out;
            } else {
                var paths = JSON.parse(paneEngine.paths_in_range(fromRow, toRow));
                var out = {};
                for (var p = 0; p < paths.length; ++p)
                    out[paths[p]] = true;
                return out;
            }
        }
        var c = cols();
        var r1 = Math.floor(fromRow / c), r2 = Math.floor(toRow / c);
        var c1 = fromRow % c, c2 = toRow % c;
        var out = {};
        for (var r = Math.min(r1, r2); r <= Math.max(r1, r2); ++r) {
            for (var cc = Math.min(c1, c2); cc <= Math.max(c1, c2); ++cc) {
                var idx = r * c + cc;
                if (idx < paneEngine.item_count)
                    out[paneEngine.path_at(idx)] = true;
            }
        }
        return out;
    }

    function selectRow(row, ctrl, shift) {
        var p = paneEngine.path_at(row);
        if (!p)
            return;
        if (pickerMode && !pickerMultiple) {
            ctrl = false;
            shift = false;
        }
        if (shift) {
            var a = anchorPath ? paneEngine.row_of(anchorPath) : -1;
            if (a < 0)
                a = row;
            selection = rangeSelect(a, row);
        } else if (ctrl) {
            var copy = Object.assign({}, selection);
            if (copy[p])
                delete copy[p];
            else
                copy[p] = true;
            selection = copy;
            anchorPath = p;
        } else {
            var one = {};
            one[p] = true;
            selection = one;
            anchorPath = p;
        }
        cursorPath = p;
    }

    function moveSelection(dx, dy, shift) {
        var n = paneEngine.item_count;
        if (n === 0)
            return;
        var c = cols();
        var cur = cursorPath ? paneEngine.row_of(cursorPath) : -1;
        var target;
        if (cur < 0) {
            target = 0;
        } else if (isList()) {
            target = cur + (dy !== 0 ? dy : dx);
        } else if (isGroupedGrid()) {
            var m = groupedFileToVisual[cur];
            if (!m) {
                target = cur + (dy !== 0 ? dy * c : dx);
            } else if (dy === 0) {
                target = cur + dx;
            } else {
                var groups = JSON.parse(paneEngine.groups_json());
                var grp = groups[m.groupIndex];
                var localIdx = cur - grp.start;
                var rowInGroup = Math.floor(localIdx / c);
                var numRowsInGroup = Math.ceil(grp.count / c);
                if (dy > 0) {
                    if (rowInGroup + 1 < numRowsInGroup) {
                        target = grp.start + (rowInGroup + 1) * c + m.col;
                        if (target >= grp.start + grp.count)
                            target = grp.start + grp.count - 1;
                    } else if (m.groupIndex + 1 < groups.length) {
                        var nextGrp = groups[m.groupIndex + 1];
                        target = nextGrp.start + Math.min(m.col, nextGrp.count - 1);
                    } else {
                        target = cur;
                    }
                } else {
                    if (rowInGroup > 0) {
                        target = grp.start + (rowInGroup - 1) * c + m.col;
                    } else if (m.groupIndex > 0) {
                        var prevGrp = groups[m.groupIndex - 1];
                        var lastRowInPrev = Math.floor((prevGrp.count - 1) / c);
                        target = prevGrp.start + Math.min(prevGrp.count - 1, lastRowInPrev * c + m.col);
                    } else {
                        target = cur;
                    }
                }
            }
        } else {
            target = cur + dx + dy * c;
        }
        target = Math.max(0, Math.min(n - 1, target));
        selectRow(target, false, shift);
        ensureVisible(target);
    }

    function ensureVisible(row) {
        if (row < 0)
            return;
        if (isList()) {
            listView.positionViewAtIndex(row, ListView.Contain);
        } else if (isGroupedGrid()) {
            var m = groupedFileToVisual[row];
            if (m) {
                groupedListView.positionViewAtIndex(m.visualRow, ListView.Contain);
            }
        } else {
            gridView.positionViewAtIndex(row, GridView.Contain);
        }
    }

    function selectFirstMatch(prefix) {
        var rows = JSON.parse(paneEngine.rows_matching(prefix + "*"));
        if (rows.length > 0) {
            selectRow(rows[0], false, false);
            ensureVisible(rows[0]);
        }
    }

    function startRename() {
        var paths = selectedPaths();
        if (paths.length === 1 && !paneEngine.read_only && paneEngine.location_kind !== "trash")
            renamingPath = paths[0];
    }

    function cancelRename() {
        renamingPath = "";
        window.defocusInputs();
    }

    function commitRename(path, newName) {
        renamingPath = "";
        // The editor took keyboard focus; give it back to the window's key
        // handler so arrows and type-to-filter keep working.
        window.defocusInputs();
        var oldName = path.substring(path.lastIndexOf("/") + 1);
        if (newName.trim().length === 0 || newName === oldName)
            return;
        var err = core.rename_item(path, newName);
        if (err.length > 0) {
            window.toast("error", err);
        } else if (paneEngine.location_kind !== "mtp") {
            var parent = path.substring(0, path.lastIndexOf("/"));
            pendingSelect = [parent + "/" + newName.trim()];
        }
    }

    function openRow(row) {
        var p = paneEngine.path_at(row);
        if (!p)
            return;
        var item = JSON.parse(paneEngine.item_json(row));
        if (pickerMode) {
            if (item.is_dir)
                paneEngine.set_path(item.path);
            else
                filePicked(item.path);
            return;
        }
        window.openItem(pane, item);
    }

    function openSelected() {
        var items = selectedItems();
        if (items.length === 1) {
            window.openItem(pane, items[0]);
        } else if (items.length > 1) {
            // Several files: open each (folders open as new tabs).
            for (var i = 0; i < items.length; ++i) {
                if (items[i].is_dir)
                    window.openInNewTab(items[i].path);
                else
                    window.openItem(pane, items[i]);
            }
        }
    }

    // Converts drop URLs to local paths (percent-decoded).
    function urlsToPaths(urls) {
        var out = [];
        for (var i = 0; i < urls.length; ++i) {
            var u = urls[i].toString();
            if (u.indexOf("mtp://") === 0) { out.push(u); continue; }
            if (u.indexOf("file://") !== 0)
                continue;
            var raw = u.substring(7);
            try {
                out.push(decodeURIComponent(raw));
            } catch (e) {
                out.push(raw);
            }
        }
        return out;
    }

    function handleDropOn(drop, destPath, mouseItem) {
        dragManager.hoverTarget = "";
        if (!drop.hasUrls || paneEngine.read_only)
            return;
        var paths = urlsToPaths(drop.urls).filter(function(p) { return p !== destPath; });
        if (paths.length === 0)
            return;
        var asCopy = (drop.source === dragProxy)
            ? dragManager.asCopy
            : ((drop.proposedAction === Qt.CopyAction) || !(drop.supportedActions & Qt.MoveAction));
        drop.accept(asCopy ? Qt.CopyAction : Qt.MoveAction);
        if (dragManager.isRmb) {
            var pt = mouseItem ? mouseItem.mapToItem(window.contentItem, drop.x, drop.y)
                               : Qt.point(drop.x, drop.y);
            rmbDropMenu.showAt(pt.x, pt.y, paths, destPath);
        } else {
            window.handleDrop(paths, destPath, asCopy);
        }
    }

    function dropTargetDir() {
        return paneEngine.location_kind === "dir" || (paneEngine.location_kind === "mtp" && !paneEngine.read_only) ? paneEngine.current_path : "";
    }

    property real animZoom: theme.zoom
    Behavior on animZoom { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
    readonly property real zoom: animZoom
    // Only the icon follows the zoom: the padding and the two-line name keep
    // their size, so a bigger zoom makes the icons fill the cells.
    readonly property real chromeScale: Math.min(1, zoom)
    readonly property int iconBox: Math.round(46 * zoom)
    readonly property int cellW: Math.round(Math.max(124 * chromeScale, iconBox + 48))
    readonly property int cellH: Math.round(iconBox + 68 * chromeScale * theme.densityFactor)
    readonly property int listRowH: Math.round(38 * Math.max(0.85, Math.min(1.3, zoom)) * theme.densityFactor)
    readonly property int iconSize: Math.round(42 * zoom)
    // Thumbnails are requested for the zoom being animated to, not every
    // step of the spring, so a zoom change loads each one once.
    readonly property int thumbBox: Math.round(46 * theme.zoom)

    ParallelAnimation {
        id: enterAnim
        NumberAnimation { target: stage; property: "opacity"; from: 0.25; to: 1.0; duration: 170; easing.type: Easing.OutCubic }
        NumberAnimation { target: stageShift; property: "y"; from: 10; to: 0; duration: 190; easing.type: Easing.OutCubic }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        // Title, item count and selection count.
        RowLayout {
            visible: pane.showHeader && !pane.showGameCarousel
            Layout.fillWidth: true
            spacing: 10

            Text {
                id: heroTitle
                text: paneEngine.is_searching_everywhere
                    ? (paneEngine.searching ? qsTr("Searching…") : qsTr("Search results"))
                    : paneEngine.current_dir_name
                color: theme.textMain
                font.pixelSize: theme.fs(24)
                font.bold: true
                font.letterSpacing: -0.5
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.minimumWidth: 60
                Accessible.role: Accessible.Heading
            }

            Rectangle {
                visible: pane.selectedCount > 0
                Layout.preferredHeight: 28
                Layout.preferredWidth: selLabel.implicitWidth + 20
                radius: theme.radiusFull
                color: theme.primaryContainer
                Text {
                    id: selLabel
                    anchors.centerIn: parent
                    text: qsTr("%n selected", "", pane.selectedCount)
                    color: theme.primaryContainerFg
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }

            Text {
                visible: paneEngine.location_kind === "mtp" && paneEngine.read_only
                text: qsTr("Choose storage")
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
            }

            LoafSegmented {
                visible: pane.isBookshelf()
                Layout.fillWidth: false
                Layout.preferredWidth: 96
                iconOnly: true
                value: pane.bookshelfArt
                options: [
                    { value: "cover", icon: "image", label: qsTr("Covers") },
                    { value: "icon", icon: "shapes", label: qsTr("Icons") }
                ]
                onSelected: function(v) { pane.bookshelfArt = v; }
                Accessible.name: qsTr("Shelf art")
            }

            Rectangle {
                Layout.preferredHeight: 28
                Layout.preferredWidth: countLabel.implicitWidth + 18
                radius: theme.radiusFull
                color: theme.surfaceContainerHigh
                Text {
                    id: countLabel
                    anchors.centerIn: parent
                    text: paneEngine.is_searching_everywhere
                        ? qsTr("%n result(s)", "", paneEngine.item_count)
                        : qsTr("%n item(s)", "", paneEngine.item_count)
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }
        }

        GameLaunchCarousel {
            Layout.fillWidth: true
            Layout.preferredHeight: implicitHeight
            visible: pane.showGameCarousel
            info: pane.gameInfo
            onLaunchRequested: function(launch) {
                if (launch && launch.kind && launch.target)
                    core.launch_action(launch.kind, launch.target);
            }
        }

        RowLayout {
            visible: pane.showGameCarousel
            Layout.fillWidth: true
            Layout.leftMargin: 16
            spacing: 10

            Text {
                text: qsTr("Other files")
                font.pixelSize: theme.fs(17)
                font.bold: true
                font.family: theme.fontFamily
                color: theme.textMain
                Layout.fillWidth: true
            }

            Rectangle {
                visible: pane.selectedCount > 0
                Layout.preferredHeight: 28
                Layout.preferredWidth: gameSelLabel.implicitWidth + 20
                radius: theme.radiusFull
                color: theme.primaryContainer
                Text {
                    id: gameSelLabel
                    anchors.centerIn: parent
                    text: qsTr("%n selected", "", pane.selectedCount)
                    color: theme.primaryContainerFg
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }

            Rectangle {
                Layout.preferredHeight: 28
                Layout.preferredWidth: gameCountLabel.implicitWidth + 18
                radius: theme.radiusFull
                color: theme.surfaceContainerHigh
                Text {
                    id: gameCountLabel
                    anchors.centerIn: parent
                    text: qsTr("%n item(s)", "", paneEngine.item_count)
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }
        }

        Item {
            id: stage
            Layout.fillWidth: true
            Layout.fillHeight: true
            transform: Translate { id: stageShift; y: 0 }
            // Connected selection.
            //
            // One canvas paints the whole selection boundary: every selected
            // cell is traced with the edges that face an unselected neighbour,
            // convex corners get a quadratic curve, and concave (inner) corners
            // get an arc from the neighbouring cells. Delegates only keep their
            // content and hover state, so no seam rectangles are needed.
            Canvas {
                id: selectionCanvas
                anchors.fill: parent
                z: 0
                antialiasing: true

                Connections {
                    target: pane
                    function onSelectionChanged() {
                        // Always here: it is the only way the canvas can
                        // learn that the selection became empty.
                        selectionCanvas.requestPaint();
                    }
                    function onListRowHChanged() {
                        if (pane.isList() && pane.selectedCount > 0)
                            selectionCanvas.requestPaint();
                    }
                }
                // Scrolling and resizing repaint the outline every frame,
                // but only when something is selected; with an empty
                // selection the canvas is blank and repaint noise is
                // unwanted work (one raster repaint per scroll frame).
                Connections {
                    target: gridView
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onContentXChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                }
                Connections {
                    target: groupedListView
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }
                Connections {
                    target: listView
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onOriginYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onHeightChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                }
                Connections {
                    target: paneEngine
                    function onView_modeChanged() {
                        if (pane.selectedCount > 0) {
                            selectionCanvas.requestPaint();
                            repaintTimer.restart();
                        }
                    }
                    function onCurrent_pathChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onGroup_byChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onGroup_ascendingChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onFilter_textChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onModelReset() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onItem_countChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onLayoutChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }
                Connections {
                    target: gridView
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onCellWidthChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onCellHeightChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }
                Connections {
                    target: listView
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }

                // Rows settle a frame or two after the model changes, so paint
                // once the delegates have their final positions.
                Timer {
                    id: repaintTimer
                    interval: 40
                    repeat: false
                    onTriggered: selectionCanvas.requestPaint()
                }
                Component.onCompleted: requestPaint()

                // Only rows near the viewport matter for painting: checking those
                // against the selection set stays cheap even after Ctrl+A in a
                // huge folder (looking up every selected path was O(selected x rows)).
                function collectSelection(visible) {
                    var sel = {};
                    visible = visible || visibleIndices();
                    for (var i = 0; i < visible.length; ++i) {
                        if (pane.selection[paneEngine.path_at(visible[i])] === true)
                            sel[visible[i]] = true;
                    }
                    return sel;
                }

                function parseListGroups() {
                    if (paneEngine.group_by === "none")
                        return null;
                    try {
                        var groups = JSON.parse(paneEngine.groups_json());
                        return (groups && groups.length > 0) ? groups : null;
                    } catch (e) {
                        return null;
                    }
                }

                function groupIndexFor(groups, idx) {
                    if (!groups)
                        return -1;
                    var lo = 0, hi = groups.length - 1;
                    while (lo <= hi) {
                        var mid = (lo + hi) >> 1;
                        var grp = groups[mid];
                        if (idx < grp.start)
                            hi = mid - 1;
                        else if (idx >= grp.start + grp.count)
                            lo = mid + 1;
                        else
                            return mid;
                    }
                    return -1;
                }

                // Resolve exact y coordinates for visible ListView rows directly
                // from materialized delegates (immune to Qt ListView originY drift
                // when section headers are present), anchoring any off-screen slack
                // rows to their adjacent materialized neighbour.
                function buildListLayout(visible, groups) {
                    var rowH = pane.listRowH;
                    var pitch = rowH + listView.spacing;
                    var groupOf = {};
                    var itemY = {};
                    for (var i = 0; i < visible.length; ++i) {
                        var idx = visible[i];
                        if (groups)
                            groupOf[idx] = groupIndexFor(groups, idx);
                        var del = listView.itemAtIndex(idx);
                        if (del)
                            itemY[idx] = del.y;
                    }
                    var sameGrp = function (a, b) {
                        return !groups || (groupOf[a] >= 0 && groupOf[a] === groupOf[b]);
                    };
                    for (var f = 1; f < visible.length; ++f) {
                        var fi = visible[f], fp = visible[f - 1];
                        if (itemY[fi] === undefined && fp === fi - 1 && itemY[fp] !== undefined)
                            itemY[fi] = itemY[fp] + pitch + (sameGrp(fp, fi) ? 0 : 28);
                    }
                    for (var b = visible.length - 2; b >= 0; --b) {
                        var bi = visible[b], bn = visible[b + 1];
                        if (itemY[bi] === undefined && bn === bi + 1 && itemY[bn] !== undefined)
                            itemY[bi] = itemY[bn] - pitch - (sameGrp(bi, bn) ? 0 : 28);
                    }
                    var ly = {};
                    var baseOffset = listView.y - listView.contentY;
                    for (var k = 0; k < visible.length; ++k) {
                        var ki = visible[k];
                        var yVal = itemY[ki];
                        if (yVal === undefined)
                            yVal = listView.originY + ki * pitch + (groups && groupOf[ki] >= 0 ? (groupOf[ki] + 1) * 28 : 0);
                        ly[ki] = Math.round(baseOffset + yVal);
                    }
                    return {
                        rowH: rowH,
                        pitch: pitch,
                        groups: groups,
                        groupOf: groupOf,
                        ly: ly
                    };
                }

                function ctxRadius() { return pane.isList() ? 11 : 18; }

                // Canvas styles need CSS strings; the QML `color` type only has
                // numeric r/g/b/a members, so build one.
                function cssColor(c) {
                    return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255)
                        + "," + Math.round(c.b * 255) + "," + c.a + ")";
                }

                property int paintErrors: 0
                onPaint: {
                    try { paintSelection(); } catch (e) {
                        if (paintErrors++ < 3) console.error("selection paint failed: " + e + " / " + e.stack);
                    }
                }

                function paintSelection() {
                    var ctx = getContext("2d");
                    ctx.clearRect(0, 0, width, height);
                    if (pane.selectedCount <= 0)
                        return;
                    var visible = visibleIndices();
                    var sel = collectSelection(visible);
                    paintBlock(ctx, sel, visible);
                }

                // Traces the outline of the selected cells and fills it.
                function paintBlock(ctx, sel, visible) {
                    // Every side of a selected cell that faces an unselected
                    // cell becomes a directed edge (clockwise, interior on the
                    // right). One row of slack on each side of the viewport
                    // keeps shapes that leave the screen open instead of
                    // closing them off at the edge.
                    var isList = pane.isList();
                    var cols = isList ? 1 : pane.cols();
                    var segs = [];
                    visible = visible || visibleIndices();
                    // Neighbours only count when they are traced too, otherwise
                    // the walk dead-ends and the fill gets cut off at the edge.
                    var traced = {};
                    for (var t = 0; t < visible.length; ++t)
                        traced[visible[t]] = true;
                    var listLayout = isList ? buildListLayout(visible, parseListGroups()) : null;
                    for (var k = 0; k < visible.length; ++k) {
                        var idx = visible[k];
                        if (!sel[idx])
                            continue;
                        var g = baseRect(idx, sel, cols, traced, listLayout);
                        if (!g.up) segs.push([g.x0, g.y0, g.x1, g.y0]);
                        if (!g.right) segs.push([g.x1, g.y0, g.x1, g.y1]);
                        if (!g.down) segs.push([g.x1, g.y1, g.x0, g.y1]);
                        if (!g.left) segs.push([g.x0, g.y1, g.x0, g.y0]);
                    }
                    if (segs.length === 0)
                        return;
                    var loops = traceLoops(segs);
                    var rad = ctxRadius();
                    ctx.save();
                    if (isList) {
                        // Clip to listView so scrolled-up selections never bleed
                        // into the header gap or behind listHeader.
                        ctx.beginPath();
                        ctx.rect(listView.x, listView.y, listView.width, listView.height);
                        ctx.clip();
                    }
                    ctx.beginPath();
                    for (var l = 0; l < loops.length; ++l)
                        addLoop(ctx, loops[l], rad);

                    ctx.fillStyle = cssColor(theme.secondaryContainer);
                    ctx.fill();
                    ctx.strokeStyle = cssColor(theme.primary);
                    ctx.lineWidth = 1.5;
                    ctx.lineJoin = "round";
                    ctx.stroke();
                    ctx.restore();
                }

                // Final rect of one row/index in canvas coordinates. Selected
                // neighbours pull the shared edge out to the grid line so two
                // adjacent cells meet exactly; unselected sides keep the inner
                // padding, which is what gives the block its soft outline.
                function baseRect(idx, sel, cols, traced, listLayout) {
                    traced = traced || {};
                    var on = function (n) { return n >= 0 && !!traced[n] && !!sel[n]; };
                    if (pane.isList()) {
                        if (!listLayout) {
                            var near = [];
                            if (idx > 0) near.push(idx - 1);
                            near.push(idx);
                            if (idx + 1 < paneEngine.item_count) near.push(idx + 1);
                            listLayout = buildListLayout(near, parseListGroups());
                        }
                        var rowH = listLayout.rowH;
                        var pitch = listLayout.pitch;
                        var groups = listLayout.groups;
                        var groupOf = listLayout.groupOf;
                        var lyMap = listLayout.ly;
                        var sameGroup = function (a, b) {
                            return !groups || (groupOf[a] >= 0 && groupOf[a] === groupOf[b]);
                        };
                        var canJoin = function (i) {
                            return i >= 0 && on(i) && on(i + 1)
                                && sameGroup(i, i + 1)
                                && lyMap[i] !== undefined
                                && lyMap[i + 1] !== undefined
                                && Math.abs(lyMap[i + 1] - (lyMap[i] + pitch)) <= 2;
                        };
                        var ly = lyMap[idx];
                        var up = canJoin(idx - 1);
                        var down = canJoin(idx);
                        return {
                            x0: 2, x1: listView.width - 2,
                            // Rows are spaced apart: a selected neighbour in the
                            // same group pulls the edge across the gap so the run
                            // is continuous and meets the next row's top exactly.
                            y0: up ? ly : ly + 2,
                            y1: down ? lyMap[idx + 1] : ly + rowH - 2,
                            up: up, down: down, left: false, right: false
                        };
                    }
                    if (pane.isGroupedGrid()) {
                        var m = pane.groupedFileToVisual[idx];
                        if (!m) return { x0: 0, x1: 0, y0: 0, y1: 0, up: false, down: false, left: false, right: false };
                        var vRow = pane.groupedRows[m.visualRow];
                        var c = m.col;
                        var cw = pane.cellW;
                        var ch = pane.cellH;
                        var isLeft = c > 0 && on(idx - 1);
                        var isRight = c < vRow.count - 1 && on(idx + 1);
                        var prevRow = m.visualRow > 0 ? pane.groupedRows[m.visualRow - 1] : null;
                        var isUp = (prevRow && !prevRow.isHeader && prevRow.count > c) && on(prevRow.startIndex + c);
                        var nextRow = m.visualRow + 1 < pane.groupedRows.length ? pane.groupedRows[m.visualRow + 1] : null;
                        var isDown = (nextRow && !nextRow.isHeader && nextRow.count > c) && on(nextRow.startIndex + c);
                        return {
                            x0: Math.round(c * cw),
                            x1: Math.round((c + 1) * cw),
                            y0: Math.round(vRow.y - groupedListView.contentY),
                            y1: Math.round(vRow.y + ch - groupedListView.contentY),
                            up: isUp, down: isDown, left: isLeft, right: isRight
                        };
                    }
                    var cw = gridView.cellWidth;
                    var ch = gridView.cellHeight;
                    var c = idx % cols;
                    var row = Math.floor(idx / cols);
                    var isUp = idx >= cols && on(idx - cols);
                    var isDown = on(idx + cols);
                    var isLeft = c > 0 && on(idx - 1);
                    var isRight = c < cols - 1 && on(idx + 1);
                    // No inset: cells must share their corners so two cells
                    // touching diagonally can be joined by one smooth outline.
                    return {
                        x0: Math.round(c * cw - gridView.contentX),
                        x1: Math.round((c + 1) * cw - gridView.contentX),
                        y0: Math.round(row * ch - gridView.contentY),
                        y1: Math.round((row + 1) * ch - gridView.contentY),
                        up: isUp, down: isDown, left: isLeft, right: isRight
                    };
                }

                // Rows that can touch the viewport, plus a row of slack.
                function visibleIndices() {
                    var out = [];
                    var count = paneEngine.item_count;
                    if (count <= 0)
                        return out;
                    if (pane.isList()) {
                        var rowH = pane.listRowH;
                        var pitch = rowH + listView.spacing;
                        var topY = listView.contentY;
                        var bottomY = topY + listView.height;
                        var first = -1, last = -1;
                        if (listView.height > 0 && listView.width > 0) {
                            var step = Math.max(8, Math.min(20, Math.floor(rowH / 2)));
                            var probeX = Math.min(10, listView.width / 2);
                            var maxScanY = Math.min(bottomY, listView.originY + listView.contentHeight);
                            for (var py = topY; py <= maxScanY; py += step) {
                                var hit = listView.indexAt(probeX, py);
                                if (hit >= 0) {
                                    first = hit;
                                    break;
                                }
                            }
                            if (first >= 0) {
                                for (var py2 = Math.max(topY, maxScanY - 1); py2 >= topY; py2 -= step) {
                                    var hit2 = listView.indexAt(probeX, py2);
                                    if (hit2 >= 0) {
                                        last = hit2;
                                        break;
                                    }
                                }
                                if (last < first)
                                    last = first;
                            }
                        }
                        if (first >= 0 && last >= 0) {
                            var lo = Math.max(0, first - 1);
                            var hi = Math.min(count - 1, last + 1);
                            for (var li = lo; li <= hi; ++li)
                                out.push(li);
                            return out;
                        }
                        var groups = parseListGroups();
                        if (groups) {
                            for (var g = 0; g < groups.length; ++g) {
                                var grp = groups[g];
                                var headerOffset = listView.originY + (g + 1) * 28;
                                var min_i = Math.max(grp.start, Math.floor((topY - pitch - headerOffset) / pitch));
                                var max_i = Math.min(grp.start + grp.count - 1, Math.ceil((bottomY + pitch - headerOffset) / pitch));
                                for (var r = min_i; r <= max_i; ++r)
                                    out.push(r);
                            }
                        } else {
                            var f0 = Math.max(0, Math.floor((topY - listView.originY) / pitch) - 1);
                            var l0 = Math.min(count - 1, Math.ceil((bottomY - listView.originY) / pitch) + 1);
                            for (var u = f0; u <= l0; ++u)
                                out.push(u);
                        }
                        return out;
                    }
                    if (pane.isGroupedGrid()) {
                        for (var i = 0; i < pane.groupedRows.length; ++i) {
                            var r = pane.groupedRows[i];
                            if (r.isHeader)
                                continue;
                            if (r.y + pane.cellH >= groupedListView.contentY - pane.cellH && r.y <= groupedListView.contentY + height + pane.cellH) {
                                for (var c = 0; c < r.count; ++c)
                                    out.push(r.startIndex + c);
                            }
                        }
                        return out;
                    }
                    var cols = pane.cols();
                    var ch = gridView.cellHeight;
                    var r0 = Math.max(0, Math.floor(gridView.contentY / ch) - 1);
                    var r1 = Math.min(Math.floor((count - 1) / cols), Math.ceil((gridView.contentY + height) / ch) + 1);
                    for (var r = r0; r <= r1; ++r) {
                        for (var c = 0; c < cols; ++c) {
                            var idx = r * cols + c;
                            if (idx < count)
                                out.push(idx);
                        }
                    }
                    return out;
                }

                // Walk the directed edges. At a vertex with two ways out (two
                // selected cells touching diagonally) keep turning as far left
                // as possible: that bridges the diagonal instead of treating
                // the cells as two separate shapes.
                function traceLoops(segs) {
                    var key = function (x, y) { return x + "," + y; };
                    var outs = {};
                    for (var i = 0; i < segs.length; ++i) {
                        var s = segs[i];
                        var k = key(s[0], s[1]);
                        if (!outs[k])
                            outs[k] = [];
                        outs[k].push({ x2: s[2], y2: s[3], used: false });
                    }

                    var loops = [];
                    for (var a = 0; a < segs.length; ++a) {
                        var s0 = segs[a];
                        var bucket = outs[key(s0[0], s0[1])];
                        if (!bucket)
                            continue;
                        var edge = null;
                        for (var b = 0; b < bucket.length; ++b) {
                            if (!bucket[b].used && bucket[b].x2 === s0[2] && bucket[b].y2 === s0[3]) {
                                edge = bucket[b];
                                break;
                            }
                        }
                        if (!edge)
                            continue;

                        var pts = [];
                        var cx = s0[0], cy = s0[1], ex = s0[2], ey = s0[3];
                        var sx = cx, sy = cy;
                        edge.used = true;
                        pts.push([cx, cy]);
                        var guard = 0;
                        while (guard++ < 200000) {
                            pts.push([ex, ey]);
                            if (ex === sx && ey === sy)
                                break;
                            var cand = outs[key(ex, ey)];
                            if (!cand)
                                break;
                            var dinx = ex - cx, diny = ey - cy;
                            var best = null, bestTurn = -1;
                            for (var j = 0; j < cand.length; ++j) {
                                var e = cand[j];
                                if (e.used)
                                    continue;
                                var dox = e.x2 - ex, doy = e.y2 - ey;
                                var turn = Math.atan2(dinx * doy - diny * dox, dinx * dox + diny * doy);
                                if (turn <= 0)
                                    turn += Math.PI * 2;
                                if (turn > bestTurn) { bestTurn = turn; best = e; }
                            }
                            if (!best)
                                break;
                            best.used = true;
                            cx = ex; cy = ey;
                            ex = best.x2; ey = best.y2;
                        }
                        // Only a loop that made it back to where it started is
                        // a real outline. A dead-ended walk would be closed by
                        // a straight line across the shape, which is the stray
                        // diagonal that flashes through the grid.
                        if (pts.length > 3 && ex === sx && ey === sy)
                            loops.push(pts);
                    }
                    return loops;
                }

                // One loop -> a path with every corner rounded. The radius is
                // clamped to half of the shorter neighbouring side so short
                // edges never fold over themselves.
                function addLoop(ctx, pts, rad) {
                    var n = pts.length;
                    if (n > 1 && pts[n - 1][0] === pts[0][0] && pts[n - 1][1] === pts[0][1])
                        n -= 1;
                    if (n < 3)
                        return;
                    ctx.moveTo((pts[0][0] + pts[1][0]) / 2, (pts[0][1] + pts[1][1]) / 2);
                    for (var i = 1; i <= n; ++i) {
                        var p = pts[i % n];
                        var prev = pts[i - 1];
                        var next = pts[(i + 1) % n];
                        var l1 = Math.sqrt(Math.pow(p[0] - prev[0], 2) + Math.pow(p[1] - prev[1], 2));
                        var l2 = Math.sqrt(Math.pow(next[0] - p[0], 2) + Math.pow(next[1] - p[1], 2));
                        ctx.arcTo(p[0], p[1], next[0], next[1], Math.max(0, Math.min(rad, l1 / 2, l2 / 2)));
                    }
                    ctx.closePath();
                }
            }

            // Empty / error / loading states.
            ColumnLayout {
                anchors.centerIn: parent
                spacing: 10
                visible: paneEngine.item_count === 0 && (!paneEngine.loading || paneEngine.error_text.length > 0)
                z: 5

                LoafIcon {
                    Layout.alignment: Qt.AlignHCenter
                    name: paneEngine.error_text.length > 0 ? "warning"
                        : (paneEngine.location_kind === "trash" ? "trash"
                        : (paneEngine.is_searching_everywhere ? "magnifying-glass" : "folder-open"))
                    size: 44
                    color: theme.textMuted
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: paneEngine.error_text.length > 0 ? theme.resolveRustMessage(paneEngine.error_text)
                        : (paneEngine.filter_text.length > 0 ? qsTr("No matching files")
                        : (paneEngine.is_searching_everywhere ? qsTr("No results")
                        : (paneEngine.location_kind === "trash" ? qsTr("Trash is empty")
                        : (paneEngine.location_kind === "recent" ? qsTr("No recent files")
                        : (paneEngine.location_kind === "starred" ? qsTr("Nothing starred yet") : qsTr("This folder is empty"))))))
                    color: theme.textMuted
                    font.pixelSize: theme.fs(14)
                    font.bold: true
                }
            }
            LoafIcon {
                id: spinner
                visible: paneEngine.loading && paneEngine.item_count === 0 && paneEngine.error_text.length === 0
                anchors.centerIn: parent
                name: "hourglass"
                size: 30
                color: theme.textMuted
                // Must stop when hidden: a running animator redraws every frame.
                RotationAnimator on rotation {
                    running: spinner.visible && theme.animate
                    from: 0; to: 360; duration: 1200; loops: Animation.Infinite
                }
            }
            DropArea {
                id: emptyDrop
                anchors.fill: parent
                keys: ["text/uri-list"]
                onDropped: function(drop) {
                    if (dragManager.hoverTarget.length > 0 || pane.dropTargetDir().length === 0)
                        return;
                    pane.handleDropOn(drop, pane.dropTargetDir(), emptyDrop);
                }
            }
            GridView {
                id: gridView
                anchors.fill: parent
                z: 1
                visible: opacity > 0.01
                opacity: (!pane.isList() && !pane.isGroupedGrid() && !pane.isBookshelf()) ? 1.0 : 0.0
                scale: (!pane.isList() && !pane.isGroupedGrid() && !pane.isBookshelf()) ? 1.0 : 0.97
                enabled: visible
                clip: true
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                cellWidth: pane.cellW
                cellHeight: pane.cellH
                cacheBuffer: theme.lowPower ? 0 : cellHeight * 2
                // Recycle cells that scroll out instead of destroying and rebuilding them.
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: true
                model: visible ? paneEngine : null
                focus: false
                Accessible.role: Accessible.List
                Accessible.name: paneEngine.current_dir_name

                add: Transition {
                    enabled: theme.animate
                    ParallelAnimation {
                        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 200 }
                        NumberAnimation { property: "scale"; from: 0.75; to: 1.0; duration: 240; easing.type: Easing.OutBack }
                    }
                }
                displaced: Transition {
                    enabled: theme.animate
                    NumberAnimation { properties: "x,y"; duration: 240; easing.type: Easing.OutCubic }
                }

                ScrollBar.vertical: ScrollBar {
                    id: gridScroll
                    policy: ScrollBar.AsNeeded
                    width: 12
                    padding: 2
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: gridScroll.pressed ? theme.primary : (gridScroll.hovered ? theme.outline : theme.outlineVariant)
                        opacity: gridScroll.active ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200 } }
                    }
                }

                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.ControlModifier
                    onWheel: function(event) { window.viewPrefs.zoom(event.angleDelta.y > 0 ? 1 : -1); }
                }

                // Rubber band selection.
                Rectangle {
                    id: band
                    parent: gridView.contentItem
                    z: 100
                    visible: false
                    color: theme.selectionBox
                    border.color: theme.primary
                    border.width: 1.5
                    radius: theme.radiusM
                }

                MouseArea {
                    id: bgMouse
                    parent: gridView.contentItem
                    width: Math.max(gridView.width, gridView.contentWidth)
                    height: Math.max(gridView.height + gridView.contentY, gridView.contentHeight)
                    z: -1
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: theme.dragAction === "select"

                    property real sx: 0
                    property real sy: 0
                    property real pointerY: 0
                    property bool active: false
                    property bool justDragged: false
                    property var base: ({})

                    function updateBand(mx, my) {
                        var x = Math.min(sx, mx), y = Math.min(sy, my);
                        var w = Math.abs(mx - sx), h = Math.abs(my - sy);
                        band.x = x; band.y = y; band.width = w; band.height = h;
                        var cw = gridView.cellWidth, ch = gridView.cellHeight;
                        var c = pane.cols();
                        var sel = Object.assign({}, base);
                        // Only the rows under the box are visited.
                        var r1 = Math.max(0, Math.floor(y / ch)), r2 = Math.floor((y + h) / ch);
                        var c1 = Math.max(0, Math.floor(x / cw)), c2 = Math.min(c - 1, Math.floor((x + w) / cw));
                        for (var r = r1; r <= r2; ++r) {
                            for (var cc = c1; cc <= c2; ++cc) {
                                var idx = r * c + cc;
                                if (idx >= paneEngine.item_count)
                                    break;
                                var l = cc * cw + 4, t = r * ch + 4;
                                if (x < l + cw - 8 && x + w > l && y < t + ch - 8 && y + h > t)
                                    sel[paneEngine.path_at(idx)] = true;
                            }
                        }
                        pane.selection = sel;
                    }

                    onPressed: function(mouse) {
                        pane.activated();
                        window.defocusInputs();
                        if (mouse.button !== Qt.LeftButton || theme.dragAction !== "select")
                            return;
                        sx = mouse.x; sy = mouse.y;
                        pointerY = mouse.y - gridView.contentY;
                        active = false;
                        base = (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) ? Object.assign({}, pane.selection) : {};
                    }
                    onPositionChanged: function(mouse) {
                        if (theme.dragAction !== "select" || !(mouse.buttons & Qt.LeftButton))
                            return;
                        pointerY = mouse.y - gridView.contentY;
                        if (!active && (Math.abs(mouse.x - sx) + Math.abs(mouse.y - sy)) > 6) {
                            active = true;
                            band.visible = true;
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: {
                        if (active) {
                            active = false;
                            band.visible = false;
                            justDragged = true;
                            resetDragged.restart();
                        }
                    }
                    onCanceled: { active = false; band.visible = false; }
                    onClicked: function(mouse) {
                        if (justDragged)
                            return;
                        if (mouse.button === Qt.RightButton) {
                            var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                            window.openEmptyMenu(pane, pt.x, pt.y);
                        } else {
                            pane.clearSelection();
                        }
                    }
                    Timer { id: resetDragged; interval: 60; onTriggered: bgMouse.justDragged = false }
                    // Scroll while dragging the band past the edges.
                    Timer {
                        interval: 20
                        repeat: true
                        running: bgMouse.active
                        onTriggered: {
                            var my = gridView.contentY + bgMouse.pointerY;
                            var top = gridView.contentY, bottom = top + gridView.height;
                            var maxY = Math.max(0, gridView.contentHeight - gridView.height);
                            if (my < top + 32 && gridView.contentY > 0)
                                gridView.contentY = Math.max(0, gridView.contentY - 12);
                            else if (my > bottom - 32 && gridView.contentY < maxY)
                                gridView.contentY = Math.min(maxY, gridView.contentY + 12);
                            else
                                return;
                            bgMouse.updateBand(bgMouse.mouseX, gridView.contentY + bgMouse.pointerY);
                        }
                    }
                }

                delegate: FileGridCard {
                    viewPane: pane
                    hostWindow: window
                    engineModel: paneEngine
                    fileDragManager: dragManager

                    required property int index
                    required property string name
                    required property string path
                    required property bool is_dir
                    required property bool is_symlink
                    required property string icon
                    required property string system_icon
                    required property bool thumbable
                    required property string thumb_id
                    required property string display_name
                    required property bool starred

                    itemIndex: index
                    itemName: name
                    itemPath: path
                    itemIsDir: is_dir
                    itemIsSymlink: is_symlink
                    itemIcon: icon
                    itemSystemIcon: system_icon
                    itemThumbable: thumbable
                    itemThumbId: thumb_id
                    itemDisplayName: display_name
                    itemStarred: starred
                }
            }

            ListView {
                id: groupedListView
                anchors.fill: parent
                z: 1
                visible: opacity > 0.01
                opacity: pane.isGroupedGrid() ? 1.0 : 0.0
                scale: pane.isGroupedGrid() ? 1.0 : 0.97
                enabled: visible
                clip: true
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: true
                model: visible ? pane.groupedRows : null
                focus: false
                Accessible.role: Accessible.List
                Accessible.name: paneEngine.current_dir_name

                ScrollBar.vertical: ScrollBar {
                    id: groupedGridScroll
                    policy: ScrollBar.AsNeeded
                    width: 12
                    padding: 2
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: groupedGridScroll.pressed ? theme.primary : (groupedGridScroll.hovered ? theme.outline : theme.outlineVariant)
                        opacity: groupedGridScroll.active ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200 } }
                    }
                }

                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.NoModifier
                    onWheel: function(event) {
                        var step = 80 * pane.zoom;
                        var maxY = Math.max(0, groupedListView.contentHeight - groupedListView.height);
                        groupedListView.contentY = Math.max(0, Math.min(maxY, groupedListView.contentY - (event.angleDelta.y > 0 ? step : -step)));
                    }
                }
                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.ControlModifier
                    onWheel: function(event) { window.viewPrefs.zoom(event.angleDelta.y > 0 ? 1 : -1); }
                }

                Rectangle {
                    id: groupedBand
                    parent: groupedListView.contentItem
                    z: 100
                    visible: false
                    color: theme.selectionBox
                    border.color: theme.primary
                    border.width: 1.5
                    radius: theme.radiusM
                }

                MouseArea {
                    id: groupedBgMouse
                    parent: groupedListView.contentItem
                    width: Math.max(groupedListView.width, groupedListView.contentWidth)
                    height: Math.max(groupedListView.height + groupedListView.contentY, groupedListView.contentHeight)
                    z: -1
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: theme.dragAction === "select"

                    property real sx: 0
                    property real sy: 0
                    property real pointerY: 0
                    property bool active: false
                    property bool justDragged: false
                    property var base: ({})

                    function updateBand(mx, my) {
                        var x = Math.min(sx, mx), y = Math.min(sy, my);
                        var w = Math.abs(mx - sx), h = Math.abs(my - sy);
                        groupedBand.x = x; groupedBand.y = y; groupedBand.width = w; groupedBand.height = h;
                        var cw = pane.cellW, ch = pane.cellH;
                        var sel = Object.assign({}, base);
                        for (var i = 0; i < pane.groupedRows.length; ++i) {
                            var r = pane.groupedRows[i];
                            if (r.isHeader)
                                continue;
                            if (y + h > r.y && y < r.y + ch) {
                                for (var c = 0; c < r.count; ++c) {
                                    var cardX = c * cw + 4;
                                    var cardY = r.y + 4;
                                    if (x < cardX + cw - 8 && x + w > cardX && y < cardY + ch - 8 && y + h > cardY) {
                                        var p = paneEngine.path_at(r.startIndex + c);
                                        if (p && p.length > 0)
                                            sel[p] = true;
                                    }
                                }
                            }
                        }
                        pane.selection = sel;
                    }

                    onPressed: function(mouse) {
                        pane.activated();
                        window.defocusInputs();
                        if (mouse.button !== Qt.LeftButton || theme.dragAction !== "select")
                            return;
                        sx = mouse.x; sy = mouse.y;
                        pointerY = mouse.y - groupedListView.contentY;
                        active = false;
                        base = (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) ? Object.assign({}, pane.selection) : {};
                    }
                    onPositionChanged: function(mouse) {
                        if (theme.dragAction !== "select" || !(mouse.buttons & Qt.LeftButton))
                            return;
                        pointerY = mouse.y - groupedListView.contentY;
                        if (!active && (Math.abs(mouse.x - sx) + Math.abs(mouse.y - sy)) > 6) {
                            active = true;
                            groupedBand.visible = true;
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: {
                        if (active) {
                            active = false;
                            groupedBand.visible = false;
                            justDragged = true;
                            groupedResetDragged.restart();
                        }
                    }
                    onCanceled: { active = false; groupedBand.visible = false; }
                    onClicked: function(mouse) {
                        if (justDragged)
                            return;
                        if (mouse.button === Qt.RightButton) {
                            var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                            window.openEmptyMenu(pane, pt.x, pt.y);
                        } else {
                            pane.clearSelection();
                        }
                    }
                    Timer { id: groupedResetDragged; interval: 60; onTriggered: groupedBgMouse.justDragged = false }
                    Timer {
                        interval: 20
                        repeat: true
                        running: groupedBgMouse.active
                        onTriggered: {
                            var my = groupedListView.contentY + groupedBgMouse.pointerY;
                            var top = groupedListView.contentY, bottom = top + groupedListView.height;
                            var maxY = Math.max(0, groupedListView.contentHeight - groupedListView.height);
                            if (my < top + 32 && groupedListView.contentY > 0)
                                groupedListView.contentY = Math.max(0, groupedListView.contentY - 12);
                            else if (my > bottom - 32 && groupedListView.contentY < maxY)
                                groupedListView.contentY = Math.min(maxY, groupedListView.contentY + 12);
                            else
                                return;
                            groupedBgMouse.updateBand(groupedBgMouse.mouseX, groupedListView.contentY + groupedBgMouse.pointerY);
                        }
                    }
                }

                delegate: Item {
                    id: visualRowItem
                    width: groupedListView.width
                    height: modelData.isHeader ? 28 : pane.cellH

                    // Header row
                    Item {
                        visible: modelData.isHeader
                        anchors.fill: parent
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 8
                            Text {
                                text: modelData.title || ""
                                font.pixelSize: theme.fs(12)
                                font.bold: true
                                color: theme.textMuted
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: theme.outlineAlpha(theme.outlineVariant)
                                opacity: 0.5
                            }
                        }
                    }

                    // Card row
                    Item {
                        id: cardRowItem
                        visible: !modelData.isHeader
                        anchors.fill: parent
                        property var rowItems: (pane.groupedVisualRevision >= 0 && !modelData.isHeader) ? JSON.parse(paneEngine.items_json_slice(modelData.startIndex, modelData.count)) : []
                        Row {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            spacing: 0
                            Repeater {
                                model: cardRowItem.rowItems
                                delegate: FileGridCard {
                                    viewPane: pane
                                    hostWindow: window
                                    engineModel: paneEngine
                                    fileDragManager: dragManager

                                    itemIndex: modelData.index
                                    itemName: modelData.name
                                    itemPath: modelData.path
                                    itemIsDir: modelData.is_dir
                                    itemIsSymlink: modelData.is_symlink
                                    itemIcon: modelData.icon
                                    itemSystemIcon: modelData.system_icon
                                    itemThumbable: modelData.thumbable
                                    itemThumbId: modelData.thumb_id
                                    itemDisplayName: modelData.display_name
                                    itemStarred: modelData.starred
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                id: listHeader
                visible: pane.isList()
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 32
                radius: theme.radiusM
                color: theme.backdropSurface(theme.surfaceContainer)
                border.width: 1
                border.color: theme.outlineAlpha(theme.outlineVariant)
                z: 2

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 16
                    anchors.rightMargin: 16
                    spacing: 12

                    Repeater {
                        model: [
                            { key: "name", label: qsTr("Name"), fill: true, show: true, defaultAsc: true },
                            { key: "modified", label: qsTr("Date Modified"), fill: false, show: pane.width >= 560, defaultAsc: true },
                            { key: "type", label: qsTr("Type"), fill: false, show: pane.width >= 720, defaultAsc: true },
                            { key: "size", label: qsTr("Size"), fill: false, show: pane.width >= 640, defaultAsc: false }
                        ]
                        delegate: Item {
                            id: headerCell
                            visible: modelData.show
                            Layout.fillWidth: modelData.fill
                            Layout.preferredWidth: modelData.fill ? 100 : pane.colWidth(modelData.key)
                            Layout.minimumWidth: modelData.fill ? 100 : 56
                            Layout.fillHeight: true

                            // Left-edge drag handle on every resizable column (dragging left widens this column and shrinks Name).
                            Item {
                                visible: !modelData.fill
                                width: 10
                                anchors.left: parent.left
                                anchors.leftMargin: -11
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                z: 4

                                Rectangle {
                                    anchors.centerIn: parent
                                    width: resizeMouse.containsMouse || resizeMouse.pressed ? 2 : 1
                                    height: resizeMouse.containsMouse || resizeMouse.pressed ? 18 : 12
                                    radius: 1
                                    color: resizeMouse.containsMouse || resizeMouse.pressed
                                           ? theme.primary
                                           : theme.outlineAlpha(theme.outlineVariant)
                                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: 100 } }
                                }

                                MouseArea {
                                    id: resizeMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.SplitHCursor
                                    preventStealing: true
                                    property real startGlobalX: 0
                                    property real startWidth: 0
                                    onPressed: function(mouse) {
                                        startGlobalX = mapToGlobal(mouse.x, 0).x;
                                        startWidth = pane.colWidth(modelData.key);
                                    }
                                    onPositionChanged: function(mouse) {
                                        if (!pressed)
                                            return;
                                        var delta = startGlobalX - mapToGlobal(mouse.x, 0).x;
                                        pane.setColWidth(modelData.key, startWidth + delta, false);
                                    }
                                    onReleased: pane.setColWidth(modelData.key, pane.colWidth(modelData.key), true)
                                    onDoubleClicked: pane.resetColWidth(modelData.key)
                                }
                            }

                            RowLayout {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 6
                                Text {
                                    text: modelData.label
                                    color: paneEngine.sort_by === modelData.key ? theme.primary : theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    font.bold: true
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                LoafIcon {
                                    visible: paneEngine.sort_by === modelData.key
                                    name: paneEngine.sort_ascending ? "sort-ascending" : "sort-descending"
                                    size: 13
                                    color: theme.primary
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                Accessible.role: Accessible.ColumnHeader
                                Accessible.name: modelData.label
                                onClicked: window.viewPrefs.sortBy(modelData.key, modelData.defaultAsc)
                            }
                        }
                    }
                }
            }

            ListView {
                id: listView
                z: 1
                visible: opacity > 0.01
                opacity: pane.isList() ? 1.0 : 0.0
                scale: pane.isList() ? 1.0 : 0.97
                enabled: visible
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                anchors.top: listHeader.bottom
                anchors.topMargin: 6
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                spacing: 3
                clip: true
                cacheBuffer: theme.lowPower ? 0 : 400
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                model: visible ? paneEngine : null
                section.property: paneEngine.group_by !== "none" ? "group_label" : ""
                section.criteria: ViewSection.FullString
                section.delegate: Item {
                    required property string section
                    width: listView.width
                    height: 28
                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 8
                        Text {
                            text: section
                            font.pixelSize: theme.fs(12)
                            font.bold: true
                            color: theme.textMuted
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            height: 1
                            color: theme.outlineAlpha(theme.outlineVariant)
                            opacity: 0.5
                        }
                    }
                }
                Accessible.role: Accessible.List
                Accessible.name: paneEngine.current_dir_name

                add: Transition {
                    enabled: theme.animate
                    NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
                }
                displaced: Transition {
                    enabled: theme.animate
                    NumberAnimation { property: "y"; duration: 200; easing.type: Easing.OutCubic }
                }

                ScrollBar.vertical: ScrollBar {
                    id: listScroll
                    policy: ScrollBar.AsNeeded
                    width: 12
                    padding: 2
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: listScroll.pressed ? theme.primary : (listScroll.hovered ? theme.outline : theme.outlineVariant)
                        opacity: listScroll.active ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200 } }
                    }
                }

                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.ControlModifier
                    onWheel: function(event) { window.viewPrefs.zoom(event.angleDelta.y > 0 ? 1 : -1); }
                }

                // Rubber band selection.
                Rectangle {
                    id: listBand
                    parent: listView.contentItem
                    z: 100
                    visible: false
                    color: Qt.rgba(theme.primary.r, theme.primary.g, theme.primary.b, theme.isDark ? 0.22 : 0.16)
                    border.color: theme.primary
                    border.width: 1.5
                    radius: theme.radiusM
                }

                MouseArea {
                    id: listBgMouse
                    parent: listView.contentItem
                    width: Math.max(listView.width, listView.contentWidth)
                    height: Math.max(listView.height + listView.contentY, listView.contentHeight)
                    z: -1
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    preventStealing: theme.dragAction === "select"

                    property real sx: 0
                    property real sy: 0
                    property real pointerY: 0
                    property bool active: false
                    property bool justDragged: false
                    property var base: ({})

                    function updateBand(mx, my) {
                        var x = Math.min(sx, mx), y = Math.min(sy, my);
                        var w = Math.abs(mx - sx), h = Math.abs(my - sy);
                        listBand.x = x; listBand.y = y; listBand.width = w; listBand.height = h;
                        var sel = Object.assign({}, base);
                        var count = paneEngine.item_count;
                        if (count > 0 && x < listView.width && x + w >= 0) {
                            var rowH = pane.listRowH;
                            var pitch = rowH + listView.spacing;
                            if (paneEngine.group_by !== "none") {
                                // Hit-test materialized delegates directly so originY drift
                                // after jumping/scrolling cannot offset the marquee box.
                                var step = Math.max(8, Math.min(20, Math.floor(rowH / 2)));
                                var probeX = Math.min(10, listView.width / 2);
                                var hitFirst = -1, hitLast = -1;
                                var scanTop = Math.max(y, listView.contentY);
                                var scanBot = Math.min(y + h, listView.contentY + listView.height);
                                for (var py = scanTop; py <= scanBot; py += step) {
                                    var idx = listView.indexAt(probeX, py);
                                    if (idx >= 0) {
                                        if (hitFirst < 0) hitFirst = idx;
                                        hitLast = idx;
                                    }
                                }
                                if (scanBot >= scanTop) {
                                    var endIdx = listView.indexAt(probeX, scanBot);
                                    if (endIdx >= 0) {
                                        if (hitFirst < 0) hitFirst = endIdx;
                                        hitLast = Math.max(hitLast, endIdx);
                                    }
                                }
                                for (var m = hitFirst; hitFirst >= 0 && m <= hitLast; ++m) {
                                    var del = listView.itemAtIndex(m);
                                    if (del && y + h > del.y && y < del.y + del.height) {
                                        var mp = paneEngine.path_at(m);
                                        if (mp && mp.length > 0)
                                            sel[mp] = true;
                                    }
                                }
                                // Cover rows scrolled outside the materialized viewport during auto-scroll.
                                var groups = [];
                                try { groups = JSON.parse(paneEngine.groups_json()); } catch (e) { groups = []; }
                                for (var g = 0; g < groups.length; ++g) {
                                    var grp = groups[g];
                                    var headerOffset = listView.originY + (g + 1) * 28;
                                    var min_i = Math.max(grp.start, Math.floor((y - headerOffset) / pitch));
                                    var max_i = Math.min(grp.start + grp.count - 1, Math.floor((y + h - headerOffset) / pitch));
                                    for (var r = min_i; r <= max_i; ++r) {
                                        var d = listView.itemAtIndex(r);
                                        var itemTop = d ? d.y : (r * pitch + headerOffset);
                                        var itemH = d ? d.height : rowH;
                                        if (y + h > itemTop && y < itemTop + itemH) {
                                            var p = paneEngine.path_at(r);
                                            if (p && p.length > 0)
                                                sel[p] = true;
                                        }
                                    }
                                }
                            } else {
                                var r1 = Math.max(0, Math.floor((y - listView.originY) / pitch));
                                var r2 = Math.min(count - 1, Math.floor((y + h - listView.originY) / pitch));
                                for (var r = r1; r <= r2; ++r) {
                                    var d = listView.itemAtIndex(r);
                                    var t = d ? d.y : (listView.originY + r * pitch);
                                    var ih = d ? d.height : rowH;
                                    if (y + h > t && y < t + ih) {
                                        var p = paneEngine.path_at(r);
                                        if (p && p.length > 0)
                                            sel[p] = true;
                                    }
                                }
                            }
                        }
                        pane.selection = sel;
                    }

                    onPressed: function(mouse) {
                        pane.activated();
                        window.defocusInputs();
                        if (mouse.button !== Qt.LeftButton || theme.dragAction !== "select")
                            return;
                        sx = mouse.x; sy = mouse.y;
                        pointerY = mouse.y - listView.contentY;
                        active = false;
                        base = (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) ? Object.assign({}, pane.selection) : {};
                    }
                    onPositionChanged: function(mouse) {
                        if (theme.dragAction !== "select" || !(mouse.buttons & Qt.LeftButton))
                            return;
                        pointerY = mouse.y - listView.contentY;
                        if (!active && (Math.abs(mouse.x - sx) + Math.abs(mouse.y - sy)) > 6) {
                            active = true;
                            listBand.visible = true;
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: {
                        if (active) {
                            active = false;
                            listBand.visible = false;
                            justDragged = true;
                            resetListDragged.restart();
                        }
                    }
                    onCanceled: { active = false; listBand.visible = false; }
                    onClicked: function(mouse) {
                        if (justDragged)
                            return;
                        if (mouse.button === Qt.RightButton) {
                            var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                            window.openEmptyMenu(pane, pt.x, pt.y);
                        } else {
                            var index = listView.indexAt(mouse.x, mouse.y);
                            if (index >= 0)
                                pane.selectRow(index, !!(mouse.modifiers & Qt.ControlModifier), !!(mouse.modifiers & Qt.ShiftModifier));
                            else
                                pane.clearSelection();
                        }
                    }
                    onDoubleClicked: function(mouse) {
                        var index = listView.indexAt(mouse.x, mouse.y);
                        if (mouse.button === Qt.LeftButton && index >= 0)
                            pane.openRow(index);
                    }
                    Timer { id: resetListDragged; interval: 60; onTriggered: listBgMouse.justDragged = false }
                    // Scroll while dragging the band past the edges.
                    Timer {
                        interval: 20
                        repeat: true
                        running: listBgMouse.active
                        onTriggered: {
                            var my = listView.contentY + listBgMouse.pointerY;
                            var top = listView.contentY, bottom = top + listView.height;
                            var minY = listView.originY;
                            var maxY = minY + Math.max(0, listView.contentHeight - listView.height);
                            if (my < top + 32 && listView.contentY > minY)
                                listView.contentY = Math.max(minY, listView.contentY - 12);
                            else if (my > bottom - 32 && listView.contentY < maxY)
                                listView.contentY = Math.min(maxY, listView.contentY + 12);
                            else
                                return;
                            listBgMouse.updateBand(listBgMouse.mouseX, listView.contentY + listBgMouse.pointerY);
                        }
                    }
                }

                footer: Item {
                    width: listView.width
                    height: 80
                }

                delegate: Item {
                    id: row
                    ListView.onPooled: rowMouse.dragging = false
                    width: listView.width
                    height: pane.listRowH

                    required property int index
                    required property string name
                    required property string path
                    required property bool is_dir
                    required property bool is_symlink
                    required property string icon
                    required property string system_icon
                    required property string category
                    required property string size_str
                    required property int modified
                    required property bool thumbable
                    required property string thumb_id
                    required property string detail
                    required property string display_name
                    required property bool starred

                    readonly property bool isSelected: !!pane.selection[path]
                    readonly property bool isCut: !!window.cutSet[path]
                    readonly property bool isDropTarget: listDrop.containsDrag
                    readonly property bool hasThumb: theme.showThumbnails && thumbable && listThumb.status === Image.Ready
                    readonly property bool isCursor: window.keyboardNavActive && pane.isActive && pane.cursorPath === path

                    Accessible.role: Accessible.ListItem
                    Accessible.name: name
                    Accessible.selected: isSelected

                    opacity: isCut ? 0.5 : 1.0

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 2
                        radius: theme.radiusM
                        color: row.isDropTarget ? theme.primaryContainer : (rowMouse.containsMouse ? theme.hoverOverlay : "transparent")
                        visible: !row.isSelected && (rowMouse.containsMouse || row.isDropTarget)
                        border.color: row.isCursor ? theme.primary : "transparent"
                        border.width: row.isCursor ? 2 : 0
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            Item {
                                width: 22; height: 22
                                Layout.alignment: Qt.AlignVCenter

                                LoafIcon {
                                    visible: !row.hasThumb && theme.iconSource === "phosphor"
                                    anchors.centerIn: parent
                                    name: row.isCut ? (row.is_dir ? "folder-dashed" : "file-dashed") : (row.icon || "file")
                                    size: 18
                                    color: row.isSelected ? theme.secondaryContainerFg
                                        : (theme.tintIcon(row.is_dir) ? theme.iconColorValue : theme.textMain)
                                }
                                Image {
                                    visible: !row.hasThumb && theme.iconSource !== "phosphor"
                                    anchors.centerIn: parent
                                    source: theme.iconSource !== "phosphor" ? window.systemIcon(row.system_icon) : ""
                                    width: 18; height: 18
                                    sourceSize.width: 36; sourceSize.height: 36
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                }
                                Rectangle {
                                    anchors.fill: parent
                                    visible: row.hasThumb
                                    radius: 6
                                    color: theme.surfaceContainerHigh
                                    clip: true
                                    Image {
                                        id: listThumb
                                        anchors.fill: parent
                                        source: theme.showThumbnails && row.thumbable && row.thumb_id.length > 0 ? ("image://thumb/" + row.thumb_id + "/cover/round") : ""
                                        fillMode: Image.PreserveAspectCrop
                                        sourceSize.width: 24; sourceSize.height: 24
                                        asynchronous: true
                                    }
                                }
                                Rectangle {
                                    visible: row.is_symlink
                                    width: 10; height: 10; radius: 5
                                    color: theme.surfaceContainer
                                    border.color: theme.outlineAlpha(theme.outlineVariant)
                                    border.width: 1
                                    anchors.bottom: parent.bottom
                                    anchors.right: parent.right
                                    LoafIcon { anchors.centerIn: parent; name: "arrow-square-out"; size: 7; color: theme.primary }
                                }
                            }

                            Loader {
                                id: listNameLoader
                                Layout.fillWidth: true
                                Layout.preferredHeight: 26
                                sourceComponent: pane.renamingPath === row.path ? listRename : listName
                                Component {
                                    id: listName
                                    ColumnLayout {
                                        spacing: 0
                                        Text {
                                            Layout.fillWidth: true
                                            text: paneEngine.is_searching_everywhere ? (row.display_name || row.name) : row.name
                                            color: row.isSelected ? theme.secondaryContainerFg : theme.textMain
                                            font.pixelSize: theme.fs(13)
                                            font.bold: row.is_dir || row.isSelected
                                            font.weight: theme.fw(row.is_dir || row.isSelected)
                                            font.family: theme.fontFamily
                                            elide: Text.ElideMiddle
                                            verticalAlignment: Text.AlignVCenter
                                        }
                                        Text {
                                            // Where search / recent / trash items live.
                                            visible: row.detail.length > 0
                                            Layout.fillWidth: true
                                            text: row.detail
                                            color: theme.textMuted
                                            font.pixelSize: theme.fs(10)
                                            font.weight: theme.fontWeight
                                            font.family: theme.fontFamily
                                            elide: Text.ElideMiddle
                                        }
                                    }
                                }
                                Component {
                                    id: listRename
                                    InlineRename {
                                        originalName: row.name
                                        isDir: row.is_dir
                                        horizontal: true
                                        onCommit: function(text) { pane.commitRename(row.path, text); }
                                        onCancel: pane.cancelRename()
                                    }
                                }
                            }

                            LoafIcon {
                                visible: row.starred
                                name: "star"
                                size: 13
                                color: theme.primary
                            }
                        }

                        Text {
                            visible: pane.width >= 560
                            Layout.preferredWidth: pane.colWidth("modified")
                            Layout.minimumWidth: 56
                            text: theme.relativeTime(row.modified)
                            color: row.isSelected ? theme.secondaryContainerFg : theme.textMuted
                            font.pixelSize: theme.fs(11)
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: pane.width >= 720
                            Layout.preferredWidth: pane.colWidth("type")
                            Layout.minimumWidth: 56
                            text: theme.categoryName(row.category)
                            color: row.isSelected ? theme.secondaryContainerFg : theme.outline
                            font.pixelSize: theme.fs(11)
                            elide: Text.ElideRight
                        }
                        Text {
                            visible: pane.width >= 640
                            Layout.preferredWidth: pane.colWidth("size")
                            Layout.minimumWidth: 56
                            text: row.size_str
                            color: row.isSelected ? theme.secondaryContainerFg : theme.textMuted
                            font.pixelSize: theme.fs(11)
                            elide: Text.ElideRight
                        }
                    }

                    DropArea {
                        id: listDrop
                        anchors.fill: parent
                        enabled: row.is_dir && !paneEngine.read_only
                        keys: ["text/uri-list"]
                        onEntered: dragManager.hover(row.path, paneEngine)
                        onExited: if (dragManager.hoverTarget === row.path) dragManager.hoverTarget = ""
                        onDropped: function(drop) { pane.handleDropOn(drop, row.path, row); }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        anchors.margins: 2
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        preventStealing: true
                        onWheel: function(wheel) { wheel.accepted = false; }

                        property point pressPt
                        property bool dragging: false

                        onPressed: function(mouse) {
                            // Keep file dragging on the icon/name. Empty space
                            // in a row belongs to the background selection box.
                            var nameWidth = listNameLoader.item ? Math.min(listNameLoader.width, listNameLoader.item.implicitWidth) : listNameLoader.width;
                            var nameEnd = listNameLoader.mapToItem(rowMouse, nameWidth, 0).x;
                            if (mouse.button === Qt.LeftButton && theme.dragAction === "select"
                                    && pane.renamingPath !== row.path && mouse.x > nameEnd + 8) {
                                mouse.accepted = false;
                                return;
                            }
                            pane.activated();
                            window.defocusInputs();
                            pressPt = Qt.point(mouse.x, mouse.y);
                            dragging = false;
                            if (mouse.button === Qt.LeftButton && !row.isSelected
                                    && !(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)))
                                pane.selectRow(row.index, false, false);
                        }
                        onPositionChanged: function(mouse) {
                            if (dragging || !(mouse.buttons & (Qt.LeftButton | Qt.RightButton)) || pane.renamingPath === row.path)
                                return;
                            // Archive members aren't real files; trashed
                            // files must be restored, not dragged out.
                            if (paneEngine.location_kind === "archive" || paneEngine.location_kind === "trash" || (paneEngine.location_kind === "mtp" && paneEngine.read_only))
                                return;
                            var dx = mouse.x - pressPt.x, dy = mouse.y - pressPt.y;
                            if (dx * dx + dy * dy >= 36) {
                                dragging = true;
                                if (!row.isSelected)
                                    pane.selectRow(row.index, false, false);
                                dragManager.isRmb = !!(mouse.buttons & Qt.RightButton);
                                dragManager.cursorPos = mapToItem(window.contentItem, mouse.x, mouse.y);
                                dragManager.begin(pane.selectedPaths(), mouse);
                            }
                        }
                        onReleased: if (dragging) { dragManager.end(); dragging = false; }
                        onCanceled: if (dragging) { dragManager.end(); dragging = false; }
                        onClicked: function(mouse) {
                            if (mouse.button === Qt.MiddleButton) {
                                window.newTab(row.path);
                                return;
                            }
                            if (mouse.button === Qt.RightButton) {
                                if (!row.isSelected)
                                    pane.selectRow(row.index, false, false);
                                var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                window.openItemMenu(pane, row.index, pt.x, pt.y);
                            } else {
                                contextMenu.close();
                                if (!(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) && theme.clickToOpen === "single") {
                                    pane.openRow(row.index);
                                    return;
                                }
                                pane.selectRow(row.index, !!(mouse.modifiers & Qt.ControlModifier), !!(mouse.modifiers & Qt.ShiftModifier));
                            }
                        }
                        onDoubleClicked: function(mouse) {
                            if (mouse.button === Qt.LeftButton)
                                pane.openRow(row.index);
                        }
                    }
                }
            }

            ListView {
                id: bookshelfView
                z: 1
                visible: opacity > 0.01
                opacity: pane.isBookshelf() ? 1.0 : 0.0
                scale: pane.isBookshelf() ? 1.0 : 0.97
                enabled: visible
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                anchors.topMargin: 8
                clip: true
                spacing: 12
                bottomMargin: 12
                boundsBehavior: Flickable.StopAtBounds
                cacheBuffer: theme.lowPower ? 0 : 300
                model: visible ? (pane.bookshelfData.shelves || []) : []

                footer: Item {
                    width: bookshelfView.width
                    height: pane.bookshelfOthers.length > 0 ? othersCol.implicitHeight + 12 : 0
                    visible: pane.bookshelfOthers.length > 0

                    Column {
                        id: othersCol
                        y: 12
                        width: parent.width
                        spacing: 8

                        Row {
                            leftPadding: 16
                            spacing: 10

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qsTr("Other files")
                                font.pixelSize: theme.fs(17)
                                font.bold: true
                                font.family: theme.fontFamily
                                color: theme.textMain
                            }

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                height: 24
                                width: othersCount.implicitWidth + 16
                                radius: theme.radiusFull
                                color: theme.surfaceContainerHigh
                                Text {
                                    id: othersCount
                                    anchors.centerIn: parent
                                    text: qsTr("%n item(s)", "", pane.bookshelfOthers.length)
                                    color: theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    font.bold: true
                                }
                            }
                        }

                        Flow {
                            width: parent.width
                            Repeater {
                                model: pane.bookshelfOthers
                                delegate: FileGridCard {
                                    required property var modelData
                                    viewPane: pane
                                    hostWindow: window
                                    engineModel: paneEngine
                                    fileDragManager: dragManager
                                    itemIndex: modelData.index
                                    itemName: modelData.name
                                    itemPath: modelData.path
                                    itemIsDir: modelData.is_dir
                                    itemIsSymlink: modelData.is_symlink
                                    itemIcon: modelData.icon
                                    itemSystemIcon: modelData.system_icon
                                    itemThumbable: modelData.thumbable
                                    itemThumbId: modelData.thumb_id
                                    itemDisplayName: modelData.display_name
                                    itemStarred: modelData.starred
                                }
                            }
                        }
                    }
                }
                Accessible.role: Accessible.List
                Accessible.name: paneEngine.current_dir_name

                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                NumberAnimation { id: bookshelfWheelAnim; target: bookshelfView; property: "contentY"; duration: theme.animate ? 220 : 0; easing.type: Easing.OutCubic }

                // Wheel scrolling for the whole bookshelf, shelves included.
                function wheelBy(event) {
                    var d = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y * theme.scrollStrength / 33;
                    var base = bookshelfWheelAnim.running ? bookshelfWheelAnim.to : contentY;
                    var minY = originY - topMargin;
                    var maxY = Math.max(minY, originY + contentHeight + bottomMargin - height);
                    var to = Math.max(minY, Math.min(maxY, base - d));
                    if (event.pixelDelta.y !== 0) {
                        bookshelfWheelAnim.stop();
                        contentY = to;
                    } else {
                        bookshelfWheelAnim.to = to;
                        bookshelfWheelAnim.restart();
                    }
                }

                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.NoModifier
                    onWheel: function(event) { bookshelfView.wheelBy(event); event.accepted = true; }
                }
                WheelHandler {
                    target: null
                    acceptedModifiers: Qt.ControlModifier
                    onWheel: function(event) { window.viewPrefs.zoom(event.angleDelta.y > 0 ? 1 : -1); }
                }

                ScrollBar.vertical: ScrollBar {
                    id: bookshelfScroll
                    policy: bookshelfView.contentHeight > bookshelfView.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                    background: Item {}
                    width: 12
                    padding: 2
                    contentItem: Rectangle {
                        implicitWidth: 6
                        radius: 3
                        color: bookshelfScroll.pressed ? theme.primary : (bookshelfScroll.hovered ? theme.outline : theme.outlineVariant)
                        opacity: bookshelfScroll.active ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200 } }
                    }
                }

                delegate: Item {
                    id: shelfRow
                    required property int index
                    required property var modelData
                    width: bookshelfView.width
                    height: shelfCard.height

                    property var shelfItems: modelData.items || []
                    readonly property bool overflows: shelfStrip.contentWidth > shelfStrip.width + 4
                    readonly property bool hasDirs: shelfItems.some(function (i) { return i.is_dir; })
                    readonly property string shelfTitle: (modelData.name || "").length > 0 ? modelData.name
                        : (hasDirs ? qsTr("Library") : qsTr("Other files"))

                    function scrollBy(dir) {
                        var target = shelfStrip.contentX + dir * shelfStrip.width * 0.8;
                        var minX = shelfStrip.originX - shelfStrip.leftMargin;
                        var maxX = shelfStrip.originX + shelfStrip.contentWidth + shelfStrip.rightMargin - shelfStrip.width;
                        shelfScrollAnim.to = Math.max(minX, Math.min(maxX, target));
                        shelfScrollAnim.restart();
                    }

                    NumberAnimation { id: shelfScrollAnim; target: shelfStrip; property: "contentX"; duration: theme.animate ? 380 : 0; easing.type: Easing.OutQuart }

                    readonly property var shelfEntry: ({ path: modelData.path || "", is_dir: true, name: shelfRow.shelfTitle })
                    readonly property bool opensFolder: (modelData.name || "").length > 0

                    Rectangle {
                        id: shelfCard
                        width: parent.width
                        height: 16 + shelfHeader.height + 8 + shelfStrip.height + 12
                        radius: theme.radiusXl
                        color: theme.backdropSurface(theme.surfaceContainer)

                        MouseArea {
                            anchors.fill: parent
                            acceptedButtons: Qt.RightButton
                            onClicked: function(mouse) {
                                pane.activated();
                                var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                window.openBookshelfMenu(pane, shelfRow.shelfEntry, pt.x, pt.y);
                            }
                        }
                    }

                    RowLayout {
                        id: shelfHeader
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 16
                        anchors.leftMargin: 16
                        anchors.rightMargin: 12
                        height: 44
                        spacing: 12

                        Item {
                            Layout.preferredWidth: 44
                            Layout.preferredHeight: 44

                            MaterialShape {
                                anchors.fill: parent
                                shape: headerHover.hovered ? MaterialShape.Cookie12Sided : MaterialShape.Cookie9Sided
                                animationDuration: theme.animate ? 350 : 0
                                rotation: headerHover.hovered ? 30 : 0
                                color: theme.secondaryContainer
                                Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springDefault; damping: theme.springDefaultDamping } }
                            }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: shelfRow.hasDirs || (modelData.name || "").length > 0 ? "game-controller" : "file"
                                size: 20
                                color: theme.secondaryContainerFg
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0

                            Text {
                                id: shelfTitleText
                                Layout.maximumWidth: implicitWidth
                                Layout.fillWidth: true
                                text: shelfRow.shelfTitle
                                font.underline: shelfRow.opensFolder && shelfHeaderMouse.containsMouse
                                font.pixelSize: theme.fs(17)
                                font.bold: true
                                font.family: theme.fontFamily
                                color: theme.textMain
                                elide: Text.ElideRight
                            }

                            Text {
                                Layout.fillWidth: true
                                text: theme.plural(shelfItems.length, qsTr("1 item"), qsTr("%1 items"))
                                font.pixelSize: theme.fs(12)
                                font.family: theme.fontFamily
                                color: theme.textMuted
                            }
                        }

                        LoafButton {
                            visible: shelfRow.overflows
                            icon: "caret-left"
                            variant: "tonal"
                            enabled: !shelfStrip.atXBeginning
                            accessibleName: qsTr("Scroll left")
                            onClicked: shelfRow.scrollBy(-1)
                        }

                        LoafButton {
                            visible: shelfRow.overflows
                            icon: "caret-right"
                            variant: "tonal"
                            enabled: !shelfStrip.atXEnd
                            accessibleName: qsTr("Scroll right")
                            onClicked: shelfRow.scrollBy(1)
                        }
                    }

                    HoverHandler { id: headerHover; target: shelfHeader }

                    // Icon, title and count together open the shelf's folder.
                    Rectangle {
                        anchors.fill: shelfHeaderMouse
                        anchors.margins: -6
                        radius: theme.radiusL
                        color: shelfRow.opensFolder && shelfHeaderMouse.containsMouse ? theme.hoverOverlay : "transparent"
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }

                    MouseArea {
                        id: shelfHeaderMouse
                        x: shelfHeader.x
                        y: shelfHeader.y
                        height: shelfHeader.height
                        width: Math.min(shelfHeader.width - (shelfRow.overflows ? 100 : 0), 56 + Math.max(shelfTitleText.implicitWidth, 80) + 8)
                        enabled: shelfRow.opensFolder
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: function(mouse) {
                            pane.activated();
                            if (mouse.button === Qt.RightButton) {
                                var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                window.openBookshelfMenu(pane, shelfRow.shelfEntry, pt.x, pt.y);
                            } else {
                                window.openItem(pane, shelfRow.shelfEntry);
                            }
                        }
                    }

                    ListView {
                        id: shelfStrip
                        anchors.top: shelfHeader.bottom
                        anchors.topMargin: 8
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: 8 + 210 + 46 + 4
                        orientation: ListView.Horizontal
                        clip: true
                        spacing: 16
                        leftMargin: 16
                        rightMargin: 16
                        boundsBehavior: Flickable.StopAtBounds
                        model: shelfItems
                        reuseItems: true
                        interactive: false

                        // Vertical wheel scrolls the bookshelf; sideways
                        // (or Shift+wheel) scrolls this shelf.
                        WheelHandler {
                            target: null
                            acceptedModifiers: Qt.KeyboardModifierMask
                            onWheel: function(event) {
                                var sideways = (event.modifiers & Qt.ShiftModifier) || Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y);
                                if (event.modifiers & Qt.ControlModifier) {
                                    window.viewPrefs.zoom(event.angleDelta.y > 0 ? 1 : -1);
                                } else if (sideways && shelfRow.overflows) {
                                    var raw = Math.abs(event.angleDelta.x) > 0 ? event.angleDelta.x : event.angleDelta.y;
                                    var d = event.pixelDelta.x !== 0 ? event.pixelDelta.x : raw * theme.scrollStrength / 33;
                                    var minX = shelfStrip.originX - shelfStrip.leftMargin;
                                    var maxX = shelfStrip.originX + shelfStrip.contentWidth + shelfStrip.rightMargin - shelfStrip.width;
                                    shelfScrollAnim.stop();
                                    shelfStrip.contentX = Math.max(minX, Math.min(maxX, shelfStrip.contentX - d));
                                } else if (!sideways) {
                                    bookshelfView.wheelBy(event);
                                }
                                event.accepted = true;
                            }
                        }

                        ScrollBar.horizontal: ScrollBar {
                            id: shelfScrollBar
                            policy: shelfRow.overflows ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                            height: 10
                            padding: 3
                            background: Item {}
                            contentItem: Rectangle {
                                implicitHeight: 4
                                radius: height / 2
                                color: shelfScrollBar.pressed ? theme.primary : (shelfScrollBar.hovered ? theme.outline : theme.outlineVariant)
                                opacity: shelfScrollBar.active || shelfScrollBar.hovered ? 1.0 : 0.0
                                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200 } }
                            }
                        }

                        delegate: Item {
                            id: discCell
                            required property int index
                            required property var modelData
                            width: disc.width
                            height: shelfStrip.height

                            DiscCard {
                                id: disc
                                y: 8
                                property var modelData: discCell.modelData
                                itemSource: modelData.source || ""
                                artMode: pane.bookshelfArt
                                itemName: modelData.name || ""
                                itemPath: modelData.path || ""
                                itemIsDir: !!modelData.is_dir
                                itemIcon: modelData.icon || "file"
                                itemSystemIcon: modelData.system_icon || ""
                                itemCover: modelData.cover || ""
                                itemDisplayName: modelData.display_name || modelData.name || ""
                                itemSubtitle: modelData.subtitle || ""
                                itemLaunch: modelData.launch || null
                                selected: pane.selection[itemPath] === true

                                onClicked: function(mouse) {
                                    pane.activated();
                                    window.defocusInputs();
                                    if (mouse.button === Qt.RightButton) {
                                        var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                        window.openBookshelfMenu(pane, modelData, pt.x, pt.y);
                                    } else {
                                        var sel = {};
                                        sel[itemPath] = true;
                                        pane.selection = sel;
                                        pane.cursorPath = itemPath;
                                        pane.anchorPath = itemPath;
                                        if (!(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) && theme.clickToOpen === "single") {
                                            window.openItem(pane, { path: itemPath, is_dir: itemIsDir, name: itemName });
                                        }
                                    }
                                }
                                onDoubleClicked: function(mouse) {
                                    if (mouse.button === Qt.LeftButton)
                                        window.openItem(pane, { path: itemPath, is_dir: itemIsDir, name: itemName });
                                }
                                onPlayClicked: {
                                    if (itemLaunch && itemLaunch.kind && itemLaunch.target)
                                        core.launch_action(itemLaunch.kind, itemLaunch.target);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
