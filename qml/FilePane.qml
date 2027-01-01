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
    readonly property var gridView: gridViewLoader.item
    readonly property var groupedListView: groupedListViewLoader.item
    readonly property var listView: listViewLoader.item ? listViewLoader.item.listView : null
    readonly property var groupedBgMouse: groupedListViewLoader.item ? groupedListViewLoader.item.bgMouse : null
    readonly property var listBgMouse: listViewLoader.item ? listViewLoader.item.bgMouse : null
    property bool isActive: true
    property bool closing: false
    property bool showHeader: true
    // Shows the per-pane close button while the split view is open.
    // Portal picker behavior: folders navigate, files are handed to the
    // picker through filePicked, and selection stays single when the
    // requesting app did not ask for multiple files.
    property bool pickerMode: false
    property bool pickerMultiple: false

    // { "/abs/path": true }
    property var selection: ({})
    readonly property int selectedCount: Object.keys(selection).length
    readonly property bool compactHeader: width < 500
    readonly property real badgeWidthLimit: compactHeader ? width : Math.max(0, (width - 90) / 2)
    onSelectionChanged: paneEngine.set_selected_size_paths(JSON.stringify(selectedPaths()))

    // Rubber-band box of the file views, in the view's content coordinates.
    component RubberBand: Rectangle {
        id: box
        property Flickable view: null
        z: 100
        visible: false
        color: theme.selectionBox
        border.color: theme.primary
        border.width: 1.5
        radius: theme.radiusM

        function stretch(sx, sy, mx, my) {
            settle.stop();
            // Kept inside the viewport, or the view cuts the border off.
            var left = view.contentX + 1, right = view.contentX + view.width - 1;
            var top = view.contentY + 1, bottom = view.contentY + view.height - 1;
            var x1 = Math.max(left, Math.min(right, Math.min(sx, mx)));
            var y1 = Math.max(top, Math.min(bottom, Math.min(sy, my)));
            x = x1;
            y = y1;
            width = Math.max(0, Math.min(right, Math.max(sx, mx)) - x1);
            height = Math.max(0, Math.min(bottom, Math.max(sy, my)) - y1);
            opacity = 1;
            visible = true;
        }

        // Closes onto `target`, the items it caught, and dissolves into their
        // highlight; with nothing caught it folds back to where the drag began.
        function release(sx, sy, target) {
            if (!theme.animate) {
                visible = false;
                return;
            }
            var to = target || Qt.rect(sx, sy, 0, 0);
            toX.to = to.x;
            toY.to = to.y;
            toW.to = to.width;
            toH.to = to.height;
            settle.restart();
        }

        ParallelAnimation {
            id: settle
            NumberAnimation { id: toX; target: box; property: "x"; duration: theme.durationNormal; easing.type: Easing.OutCubic }
            NumberAnimation { id: toY; target: box; property: "y"; duration: theme.durationNormal; easing.type: Easing.OutCubic }
            NumberAnimation { id: toW; target: box; property: "width"; duration: theme.durationNormal; easing.type: Easing.OutCubic }
            NumberAnimation { id: toH; target: box; property: "height"; duration: theme.durationNormal; easing.type: Easing.OutCubic }
            NumberAnimation { target: box; property: "opacity"; to: 0; duration: theme.durationNormal; easing.type: Easing.InCubic }
            onFinished: box.visible = false
        }
    }

    function formatCountWithSize(countText, sizeText, sizeState) {
        if (sizeState === "calculating")
            return countText + " · " + qsTr("…");
        if (sizeState === "ready" && sizeText !== "")
            return countText + " · " + sizeText;
        if (sizeState === "used" && sizeText !== "")
            return countText + " · " + qsTr("%1 used").arg(sizeText);
        if (sizeState === "partial" && sizeText !== "")
            return countText + " · " + qsTr("%1 (partial)").arg(sizeText);
        if (sizeState === "unavailable")
            return countText + " · " + qsTr("unavailable");
        return countText;
    }
    property string anchorPath: ""
    property string cursorPath: ""
    // Path whose name is being edited inline ("" = none).
    property string renamingPath: ""
    // Selected after the next load (new folder, pasted items, ...).
    property var pendingSelect: []
    // Git state of the folder shown here ({} outside a repository).
    property var gitInfo: ({})
    readonly property var gitFiles: gitInfo.files || ({})
    function refreshGit() {
        if (paneEngine.location_kind === "dir" && paneEngine.current_path.length > 0)
            core.git_status(paneEngine.current_path);
        else
            pane.gitInfo = ({});
    }
    function gitText() {
        var g = pane.gitInfo;
        var parts = [g.branch];
        if (g.changed > 0) parts.push(qsTr("%n changed", "", g.changed));
        if (g.ahead > 0) parts.push("↑" + g.ahead);
        if (g.behind > 0) parts.push("↓" + g.behind);
        return parts.join(" · ");
    }
    function gitBadgeColor(letter) {
        return letter === "U" || letter === "D" ? theme.danger
            : letter === "A" ? theme.surfaceContainer : theme.primary;
    }
    function gitBadgeTip(letter) {
        return letter === "M" ? qsTr("Changed")
            : letter === "A" ? qsTr("New")
            : letter === "D" ? qsTr("Deleted")
            : letter === "U" ? qsTr("Conflict") : "";
    }
    // The remote's web page for an item in this repository ("" if none).
    function gitWebLink(path, isDir) {
        var g = pane.gitInfo;
        if (!g.web || !g.root || g.branch === "Detached") return "";
        var rel = path === g.root ? "" : path.substring(g.root.length + 1);
        if (rel.length === 0) return g.web;
        var sep = g.host === "GitLab" ? "/-/" : "/";
        // A branch that was never pushed has no page; HEAD is the default branch.
        var ref = g.upstream ? g.branch : "HEAD";
        return g.web + sep + (isDir ? "tree" : "blob") + "/" + ref.split("/").map(encodeURIComponent).join("/")
            + "/" + rel.split("/").map(encodeURIComponent).join("/");
    }
    function gitWebLabel() {
        return pane.gitInfo.host ? qsTr("Open on %1").arg(pane.gitInfo.host) : qsTr("Open Remote in Browser");
    }
    function openGitMenu(mx, my) {
        var g = pane.gitInfo;
        var path = paneEngine.current_path;
        var m = [];
        if (g.upstream) {
            m.push({ text: qsTr("Pull"), icon: "arrow-down", action: function() { window.toast("info", qsTr("Pulling…")); core.git_sync(path, "pull"); } });
            m.push({ text: qsTr("Push"), icon: "arrow-up", action: function() { window.toast("info", qsTr("Pushing…")); core.git_sync(path, "push"); } });
            m.push({ text: qsTr("Fetch"), icon: "arrows-clockwise", action: function() { core.git_sync(path, "fetch"); } });
        } else if (g.remote && g.branch !== "Detached") {
            m.push({ text: qsTr("Publish Branch"), icon: "arrow-up", action: function() { window.toast("info", qsTr("Publishing %1…").arg(g.branch)); core.git_sync(path, "publish"); } });
        }
        var here = pane.gitWebLink(path, true);
        if (here.length > 0)
            m.push({ text: pane.gitWebLabel(), icon: "arrow-square-out", separatorBefore: m.length > 0, action: function() { core.open_uri(here); } });
        m.push({ text: qsTr("Copy Branch Name"), icon: "copy-simple", separatorBefore: m.length > 0 && here.length === 0, action: function() { nativeBridge.setClipboardText(g.branch); window.toast("info", qsTr("Branch name copied")); } });
        if (g.root !== path)
            m.push({ text: qsTr("Go to Repository Root"), icon: "folder", action: function() { paneEngine.set_path(g.root); } });
        window.openContextMenu(m, mx, my);
    }
    Connections {
        target: core
        function onGit_status_ready(path, json) {
            if (path !== paneEngine.current_path) return;
            try { pane.gitInfo = JSON.parse(json); } catch (e) { pane.gitInfo = ({}); }
        }
    }

    // Syncthing state of the folder shown here ({} when it isn't synced).
    property var syncInfo: ({})
    readonly property bool syncBusy: !!syncInfo.id && !syncInfo.paused && syncInfo.state !== "idle"
    function refreshSync() {
        if (paneEngine.location_kind === "dir" && paneEngine.current_path.length > 0)
            core.syncthing_status(paneEngine.current_path);
        else
            pane.syncInfo = ({});
    }
    function syncText() {
        var s = pane.syncInfo;
        if (s.paused) return qsTr("Sync paused");
        if (s.errors > 0) return qsTr("Sync errors");
        if (s.state === "syncing" || s.state === "sync-preparing") return qsTr("Syncing %1%").arg(s.percent);
        if (s.state === "scanning" || s.state === "scan-waiting") return qsTr("Checking for changes");
        if (s.state === "error") return qsTr("Sync stopped");
        if (s.percent < 100) return qsTr("Out of sync");
        return qsTr("Synced");
    }
    function openSyncMenu(mx, my) {
        var s = pane.syncInfo;
        var path = paneEngine.current_path;
        window.openContextMenu([
            { text: qsTr("Rescan Now"), icon: "arrows-clockwise", action: function() { core.syncthing_rescan(s.id, path); } },
            { text: s.paused ? qsTr("Resume Syncing") : qsTr("Pause Syncing"), icon: s.paused ? "play" : "pause",
              action: function() { core.syncthing_set_paused(s.id, !s.paused, path); } },
            { text: qsTr("Open Syncthing"), icon: "arrow-square-out", separatorBefore: true, action: function() { core.open_uri(s.url); } }
        ], mx, my);
    }
    Connections {
        target: core
        function onSyncthing_status_ready(path, json) {
            if (path !== paneEngine.current_path) return;
            try { pane.syncInfo = JSON.parse(json); } catch (e) { pane.syncInfo = ({}); }
        }
    }
    Timer {
        // Only polls inside a synced folder: quickly while it changes, slowly at rest.
        interval: pane.syncBusy ? 3000 : 30000
        running: pane.visible && !!pane.syncInfo.id
        repeat: true
        onTriggered: pane.refreshSync()
    }
    property bool pendingRename: false

    signal activated()
    signal filePicked(string path)

    LoafEngine {
        id: paneEngine
        onCurrent_pathChanged: {
            if (typeof nativeBridge !== "undefined" && nativeBridge && "cancelScrollAnimation" in nativeBridge)
                nativeBridge.cancelScrollAnimation();
            if (typeof dragManager !== "undefined" && dragManager)
                dragManager.clearHoverForEngine(paneEngine);
            pane.clearSelection();
            pane.renamingPath = "";
            // Pending selections belong to the folder they were made for.
            pane.pendingSelect = [];
            pane.pendingRename = false;
            pane.syncInfo = ({});
            pane.gitInfo = ({});
            pane.refreshSync();
            var dragInProgress = (typeof dragManager !== "undefined" && dragManager && dragManager.active)
                || (typeof nativeBridge !== "undefined" && nativeBridge && nativeBridge.hasActiveDrag());
            if (theme.animate && !dragInProgress)
                enterAnim.restart();
        }
        onLoaded: {
            pane.afterLoad();
            pane.refreshGit();
            if (pane.selectedCount > 0)
                paneEngine.set_selected_size_paths(JSON.stringify(pane.selectedPaths()));
            if (typeof nativeBridge !== "undefined" && nativeBridge && nativeBridge.hasActiveDrag())
                Qt.callLater(pane.resyncDragAfterLoad);
        }
        // Filtering and hidden-file toggles hide rows without a reload:
        // hidden items must not stay selected (Delete would hit them).
        onFilter_textChanged: { Qt.callLater(pane.trimSelection); Qt.callLater(pane.selectBestMatch); Qt.callLater(pane.rebuildBookshelfOthers); }
        onShow_hiddenChanged: Qt.callLater(pane.trimSelection)
        onShow_backupChanged: Qt.callLater(pane.trimSelection)
        onSort_byChanged: pane.scheduleVisualRows()
        onItem_countChanged: { pane.scheduleVisualRows(); Qt.callLater(pane.selectBestMatch); Qt.callLater(pane.rebuildBookshelfOthers); }
        onModelReset: pane.scheduleVisualRows()
        onLayoutChanged: pane.scheduleVisualRows()
        onView_modeChanged: { pane.scheduleVisualRows(); if (paneEngine.view_mode === "bookshelf") { pane.reloadBookshelf(); paneEngine.refresh_bookshelf_metadata(); } }
        onGroup_byChanged: pane.scheduleVisualRows()
        onGroup_ascendingChanged: pane.scheduleVisualRows()
        onSort_ascendingChanged: pane.scheduleVisualRows()
        onRowsInserted: pane.scheduleVisualRows()
        onRowsRemoved: pane.scheduleVisualRows()
        onDataChanged: pane.scheduleVisualRows()
        onBookshelf_changed: pane.reloadBookshelf()
    }

    property int groupedVisualRevision: 0

    property var groupedRows: []
    property var groupedGroupTops: []
    property var groupedFileToVisual: []

    property var bookshelfData: ({ shelves: [], shelved: [] })
    property bool bookshelfLoading: false
    property var bookshelfOthers: []
    // Covers come from SteamGridDB, so they need a key it accepts.
    readonly property bool coversWork: core.sgdb_status === "ok"
    onCoversWorkChanged: if (coversWork && bookshelfArt === "cover" && paneEngine.view_mode === "bookshelf") paneEngine.refresh_bookshelf_metadata()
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
        core.check_sgdb_key(false);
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
        if (paneEngine.location_kind !== "dir") {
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
    readonly property var builtinColumns: [
        { key: "modified", label: qsTr("Date Modified"), category: "Basic", width: 150, quick: true, default_asc: true },
        { key: "type", label: qsTr("Type"), category: "Basic", width: 100, quick: true, default_asc: true },
        { key: "size", label: qsTr("Size"), category: "Basic", width: 80, quick: true, default_asc: false }
    ]
    readonly property var extraColumnCatalog: {
        try { return JSON.parse(paneEngine.all_columns_json() || "[]"); } catch (e) { return []; }
    }
    readonly property var allOptionalColumns: pane.builtinColumns.concat(pane.extraColumnCatalog)
    property var visibleColumnKeys: pane.loadVisibleColumns()
    readonly property var activeHeaderColumns: {
        var cols = [{ key: "name", label: qsTr("Name"), fill: true, width: 100, defaultAsc: true }];
        for (var i = 0; i < pane.visibleColumnKeys.length; ++i) {
            var k = pane.visibleColumnKeys[i];
            var def = pane.findColumnDef(k);
            if (!def)
                continue;
            cols.push({
                key: def.key,
                label: def.label,
                fill: false,
                width: pane.colWidth(def.key),
                defaultAsc: def.default_asc !== false
            });
        }
        return cols;
    }

    function findColumnDef(key) {
        for (var i = 0; i < pane.allOptionalColumns.length; ++i) {
            if (pane.allOptionalColumns[i].key === key)
                return pane.allOptionalColumns[i];
        }
        return null;
    }

    function loadVisibleColumns() {
        var defaults = ["modified", "type", "size"];
        if (typeof core === "undefined" || !core)
            return defaults;
        try {
            var raw = core.get_setting("listVisibleColumns");
            if (raw && raw.length > 0) {
                var parsed = JSON.parse(raw);
                if (Array.isArray(parsed))
                    return parsed;
            }
        } catch (e) {}
        return defaults;
    }

    function syncExtraColumns() {
        var extras = [];
        for (var i = 0; i < pane.visibleColumnKeys.length; ++i) {
            var k = pane.visibleColumnKeys[i];
            if (k !== "modified" && k !== "type" && k !== "size")
                extras.push(k);
        }
        paneEngine.set_extra_columns(JSON.stringify(extras));
    }

    function toggleColumn(key) {
        var copy = pane.visibleColumnKeys.slice();
        var idx = copy.indexOf(key);
        if (idx === -1)
            copy.push(key);
        else
            copy.splice(idx, 1);
        pane.visibleColumnKeys = copy;
        if (typeof core !== "undefined" && core)
            core.set_setting("listVisibleColumns", JSON.stringify(copy));
        pane.syncExtraColumns();
    }

    function resetColumns() {
        pane.visibleColumnKeys = ["modified", "type", "size"];
        if (typeof core !== "undefined" && core)
            core.set_setting("listVisibleColumns", JSON.stringify(pane.visibleColumnKeys));
        pane.syncExtraColumns();
    }

    function openHeaderColumnMenu(mx, my) {
        var items = [];
        for (var i = 0; i < pane.allOptionalColumns.length; ++i) {
            var c = pane.allOptionalColumns[i];
            if (!c.quick && pane.visibleColumnKeys.indexOf(c.key) === -1)
                continue;
            (function(col) {
                var on = pane.visibleColumnKeys.indexOf(col.key) !== -1;
                items.push({
                    itemKey: "column_toggle",
                    text: col.label,
                    icon: on ? "check" : "",
                    checked: on,
                    action: function() { pane.toggleColumn(col.key); }
                });
            })(c);
        }
        items.push({
            itemKey: "column_more",
            text: qsTr("More…"),
            icon: "sliders-horizontal",
            separatorBefore: true,
            action: function() {
                columnPickerDialogLoader.active = true;
                if (columnPickerDialogLoader.item) columnPickerDialogLoader.item.open();
            }
        });
        items.push({
            itemKey: "column_reset",
            text: qsTr("Reset Default Columns"),
            icon: "arrow-counter-clockwise",
            action: function() { pane.resetColumns(); }
        });
        // The file picker has no menu settings.
        if (typeof window !== "undefined" && window.menus) {
            items = window.menus.apply(items);
            if (items.length === 0)
                return;
        }
        headerColumnMenuLoader.active = true;
        if (headerColumnMenuLoader.item) {
            headerColumnMenuLoader.item.model = items;
            headerColumnMenuLoader.item.openAt(mx, my);
        }
    }

    Component.onCompleted: pane.syncExtraColumns()

    function isBookshelf() {
        return paneEngine.view_mode === "bookshelf";
    }
    function isGroupedGrid() {
        return !isList() && !isBookshelf() && paneEngine.group_by !== "none";
    }

    property bool visualRowsPending: false
    function scheduleVisualRows() {
        if (!visualRowsPending) {
            visualRowsPending = true;
            Qt.callLater(updateVisualRows);
        }
    }

    onWidthChanged: scheduleVisualRows()
    onCellWChanged: scheduleVisualRows()
    onCellHChanged: scheduleVisualRows()

    Timer {
        id: midnightTimer
        interval: 15000
        repeat: true
        running: pane.visible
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

    // ListView shifts originY as it re-estimates row heights, so a row's place
    // comes from its delegate whenever there is one.
    function groupedRowY(visualRow) {
        var lv = pane.groupedListView;
        var item = lv.itemAtIndex(visualRow);
        return item ? item.y : lv.originY + pane.groupedRows[visualRow].y;
    }

    function updateVisualRows() {
        visualRowsPending = false;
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
            } else {
                // The new name is not listed yet: don't keep the old one selected.
                trimSelection();
            }
        } else {
            // Drop paths that vanished (deleted / renamed elsewhere).
            trimSelection();
        }
        selectBestMatch();
    }

    // The result selected by itself while searching: what Enter opens.
    property string autoSelected: ""
    readonly property bool selectionIsAutomatic: selectedCount === 1 && selection[autoSelected] === true

    // Keeps the first match selected until something is picked by hand.
    function selectBestMatch() {
        if (pickerMode || !(paneEngine.is_searching_everywhere || paneEngine.filter_text.length > 0))
            return;
        if (paneEngine.item_count === 0 || (selectedCount > 0 && !selectionIsAutomatic))
            return;
        var first = paneEngine.path_at(0);
        if (first !== autoSelected || selectedCount === 0)
            selectRow(0, false, false);
        autoSelected = first;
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
        return isList() ? 1 : Math.max(1, Math.floor(stage.width / pane.cellW));
    }

    function isList() {
        return paneEngine.view_mode === "list";
    }

    function previewAnchor() {
        var target = Overlay.overlay;
        var idx = pane.cursorPath ? paneEngine.row_of(pane.cursorPath) : -1;
        if (idx < 0 && paneEngine.item_count > 0)
            idx = 0;
        if (idx < 0) {
            var center = pane.mapToItem(target, pane.width / 2, pane.height / 2);
            return { x: center.x - 60, y: center.y - 40, w: 120, h: 80 };
        }

        if (isList() && typeof listView !== "undefined" && listView) {
            var rowH = pane.listRowH;
            var ly = idx * (rowH + listView.spacing) - listView.contentY;
            var pt = listView.mapToItem(target, 40, ly);
            return { x: pt.x, y: pt.y, w: Math.min(listView.width - 80, 480), h: rowH };
        }

        if (isGroupedGrid() && typeof groupedListView !== "undefined" && groupedListView) {
            var m = groupedFileToVisual[idx];
            if (m) {
                var row = groupedRows[m.visualRow];
                if (row) {
                    var cw = pane.cellW;
                    var ch = pane.cellH;
                    var gx = m.col * cw + 4;
                    var gy = row.y + 4 - groupedListView.contentY;
                    var gpt = groupedListView.mapToItem(target, gx, gy);
                    return { x: gpt.x, y: gpt.y, w: Math.max(40, cw - 8), h: Math.max(40, ch - 8) };
                }
            }
        }

        if (typeof gridView !== "undefined" && gridView) {
            var c = cols();
            var row = Math.floor(idx / c);
            var col = idx % c;
            var gx = col * gridView.cellWidth - gridView.contentX;
            var gy = row * gridView.cellHeight - gridView.contentY;
            var gpt = gridView.mapToItem(target, gx, gy);
            return { x: gpt.x, y: gpt.y, w: gridView.cellWidth, h: gridView.cellHeight };
        }

        var fallback = pane.mapToItem(target, pane.width / 2, pane.height / 2);
        return { x: fallback.x - 60, y: fallback.y - 40, w: 120, h: 80 };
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

    // A band selection has no anchor of its own. Give it one when the drag
    // ends, so a following Shift+click or Shift+arrow extends the band
    // instead of collapsing the selection to the first row.
    function anchorBand(base, forward) {
        var lo = -1, hi = -1;
        for (var p in selection) {
            if (base[p])
                continue;
            var r = paneEngine.row_of(p);
            if (r < 0)
                continue;
            if (lo < 0 || r < lo)
                lo = r;
            if (r > hi)
                hi = r;
        }
        if (lo < 0)
            return;
        anchorPath = paneEngine.path_at(forward ? lo : hi);
        cursorPath = paneEngine.path_at(forward ? hi : lo);
    }

    // Whether a band drag ran forward in reading order, judged by the axis
    // it moved along most. A box drawn across a single grid row moves mostly
    // sideways, so the vertical sign alone picks the wrong end.
    function bandForward(sx, sy, ex, ey) {
        if (Math.abs(ey - sy) > Math.abs(ex - sx))
            return ey > sy;
        return ex >= sx;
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
            if (listView)
                listView.positionViewAtIndex(row, ListView.Contain);
        } else if (isGroupedGrid()) {
            var m = groupedFileToVisual[row];
            if (m && groupedListView) {
                groupedListView.positionViewAtIndex(m.visualRow, ListView.Contain);
            }
        } else if (gridView) {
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
        // A top-level archive member starts after '#', not after a slash.
        var cut = Math.max(path.lastIndexOf("/"), path.startsWith("archive://") ? path.indexOf("#") : -1);
        var oldName = path.substring(cut + 1);
        if (newName.trim().length === 0 || newName === oldName) {
            renamingPath = "";
            window.defocusInputs();
            return;
        }
        var err = core.rename_item(path, newName);
        if (err.length > 0) {
            window.toast("error", err);
            return;
        }
        renamingPath = "";
        // The editor took keyboard focus; give it back to the window's key
        // handler so arrows and type-to-filter keep working.
        window.defocusInputs();
        if (paneEngine.location_kind !== "mtp") {
            pendingSelect = [path.substring(0, cut + 1) + newName.trim()];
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
        dragManager.clearHover();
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
            window.showRmbDropMenu(pt.x, pt.y, paths, destPath);
        } else {
            window.handleDrop(paths, destPath, asCopy);
        }
    }

    function resyncDragAfterLoad() {
        if (typeof nativeBridge === "undefined" || !nativeBridge || !nativeBridge.hasActiveDrag())
            return;
        if (isList()) {
            if (listView)
                listView.forceLayout();
        } else if (isGroupedGrid()) {
            if (groupedListView)
                groupedListView.forceLayout();
        } else if (gridView) {
            gridView.forceLayout();
        }
        nativeBridge.resyncDragHover(pane.Window.window || window);
    }

    function dropTargetDir() {
        return paneEngine.location_kind === "dir" || ((paneEngine.location_kind === "mtp" || paneEngine.location_kind === "archive") && !paneEngine.read_only) ? paneEngine.current_path : "";
    }

    property real animZoom: theme.zoom
    Behavior on animZoom { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
    readonly property real zoom: animZoom
    // Only the icon follows the zoom: the padding and the two-line name keep
    // their size, so a bigger zoom makes the icons fill the cells.
    readonly property real chromeScale: Math.min(1, zoom)
    readonly property int iconBox: Math.round(46 * zoom)
    // A cell must never be wider than the pane: at 800% zoom in a narrow split
    // GridView only scrolls vertically, so an oversized cell clips its card.
    readonly property int cellW: Math.round(Math.min(
        Math.max(124 * chromeScale, iconBox + 48),
        pane.width > 148 ? pane.width - 8 : 124))
    readonly property int cellH: Math.round(iconBox + 68 * chromeScale * theme.densityFactor)
    readonly property int listRowH: Math.round(38 * Math.max(0.85, Math.min(1.3, zoom)) * theme.densityFactor)
    readonly property int iconSize: Math.round(42 * zoom)
    // Bookshelf covers follow the icon size; sqrt keeps the 4x-8x levels usable.
    readonly property int discWidth: Math.round(140 * Math.sqrt(zoom))
    // Thumbnails are requested for the zoom being animated to, not every
    // step of the spring, so a zoom change loads each one once.
    readonly property int thumbBox: Math.round(46 * theme.zoom)

    ParallelAnimation {
        id: enterAnim
        NumberAnimation { target: stage; property: "opacity"; from: 0.25; to: 1.0; duration: 170; easing.type: Easing.OutCubic }
        NumberAnimation { target: stageShift; property: "y"; from: 10; to: 0; duration: 190; easing.type: Easing.OutCubic }
    }

    // Touchpad pinch changes the icon size.
    PinchHandler {
        target: null
        enabled: theme.gesturePinch === "zoom" && !pane.pickerMode
            && !(window.quickLook && window.quickLook.visible)
        property real last: 1
        onActiveChanged: last = 1
        onActiveScaleChanged: {
            if (!active || (activeScale / last < 1.2 && activeScale / last > 0.83))
                return;
            window.setActivePane(pane);
            window.viewPrefs.zoom(activeScale > last ? 1 : -1);
            last = activeScale;
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        // Title, item count and selection count.
        GridLayout {
            visible: pane.showHeader && !pane.showGameCarousel
            Layout.fillWidth: true
            columns: pane.compactHeader ? 1 : 7
            columnSpacing: 10
            rowSpacing: 6

            Text {
                id: heroTitle
                text: paneEngine.is_searching_everywhere
                    ? (paneEngine.searching ? qsTr("Searching…") : qsTr("Search results"))
                    : paneEngine.current_dir_name
                color: theme.textMain
                font.pixelSize: theme.hfs(24)
                font.family: theme.headerFontFamily
                font.weight: theme.hfw()
                font.letterSpacing: -0.5
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.minimumWidth: 60
                Accessible.role: Accessible.Heading
            }

            Rectangle {
                id: selBadge
                visible: pane.selectedCount > 0 && pane.width >= 420
                Layout.preferredHeight: 28
                Layout.preferredWidth: Math.min(selLabel.implicitWidth + 20, pane.badgeWidthLimit)
                Layout.maximumWidth: pane.badgeWidthLimit
                radius: theme.pillRadius(width, height)
                color: theme.primaryContainer
                HoverHandler {
                    id: selHover
                    onHoveredChanged: {
                        if (typeof tooltip === "undefined")
                            return;
                        if (hovered && selLabel.truncated)
                            tooltip.show(selBadge, selLabel.text);
                        else
                            tooltip.hide(selBadge);
                    }
                }
                Accessible.role: Accessible.StaticText
                Accessible.name: selLabel.text
                Text {
                    id: selLabel
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    text: pane.formatCountWithSize(
                        qsTr("%n selected", "", pane.selectedCount),
                        paneEngine.selection_size_text,
                        paneEngine.selection_size_state
                    )
                    Accessible.name: text
                    color: theme.primaryContainerFg
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }

            Rectangle {
                id: gitBadge
                visible: !!pane.gitInfo.branch
                Layout.preferredHeight: 28
                Layout.preferredWidth: Math.min(gitRow.implicitWidth + 20, pane.badgeWidthLimit)
                Layout.maximumWidth: pane.badgeWidthLimit
                radius: theme.pillRadius(width, height)
                color: gitArea.containsMouse ? theme.surfaceContainerHighest : theme.surfaceContainerHigh
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Git: %1").arg(pane.gitText())
                Row {
                    id: gitRow
                    anchors.centerIn: parent
                    spacing: 6
                    LoafIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        size: 14
                        name: "git-branch"
                        color: theme.textMuted
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: pane.gitText()
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        font.bold: true
                    }
                }
                MouseArea {
                    id: gitArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) {
                        var pt = mapToItem(window.contentItem, 0, height + 4);
                        pane.openGitMenu(pt.x, pt.y);
                    }
                }
            }

            Rectangle {
                id: syncBadge
                visible: !!pane.syncInfo.id
                Layout.preferredHeight: 28
                Layout.preferredWidth: Math.min(syncRow.implicitWidth + 20, pane.badgeWidthLimit)
                Layout.maximumWidth: pane.badgeWidthLimit
                radius: theme.pillRadius(width, height)
                color: syncArea.containsMouse ? theme.surfaceContainerHighest : theme.surfaceContainerHigh
                Accessible.role: Accessible.Button
                Accessible.name: pane.syncText()
                Row {
                    id: syncRow
                    anchors.centerIn: parent
                    spacing: 6
                    LoafIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        size: 14
                        name: pane.syncInfo.paused ? "pause"
                            : (pane.syncInfo.errors > 0 || pane.syncInfo.state === "error") ? "warning-circle"
                            : pane.syncBusy ? "arrows-clockwise" : "cloud-check"
                        color: (pane.syncInfo.errors > 0 || pane.syncInfo.state === "error") ? theme.danger : theme.textMuted
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: pane.syncText()
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        font.bold: true
                    }
                }
                MouseArea {
                    id: syncArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: if (typeof tooltip !== "undefined")
                        tooltip.show(syncBadge, qsTr("Synced by Syncthing as “%1”").arg(pane.syncInfo.label || ""))
                    onExited: if (typeof tooltip !== "undefined") tooltip.hide(syncBadge)
                    onClicked: function(mouse) {
                        var pt = mapToItem(window.contentItem, 0, height + 4);
                        pane.openSyncMenu(pt.x, pt.y);
                    }
                }
            }

            Text {
                visible: paneEngine.location_kind === "mtp" && paneEngine.read_only
                text: qsTr("Choose storage")
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
            }

            LoafSegmented {
                visible: pane.isBookshelf() && pane.coversWork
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
                id: countBadge
                visible: pane.width >= 420
                Layout.preferredHeight: 28
                Layout.preferredWidth: Math.min(countLabel.implicitWidth + 18, pane.badgeWidthLimit)
                Layout.maximumWidth: pane.badgeWidthLimit
                radius: theme.pillRadius(width, height)
                color: theme.surfaceContainerHigh
                HoverHandler {
                    id: countHover
                    onHoveredChanged: {
                        if (typeof tooltip === "undefined")
                            return;
                        if (hovered && (paneEngine.directory_size_state === "used" || countLabel.truncated)) {
                            tooltip.show(countBadge, paneEngine.directory_size_state === "used"
                                ? qsTr("Filesystem used space includes system and reserved content and does not follow filters.")
                                : countLabel.text);
                        } else {
                            tooltip.hide(countBadge);
                        }
                    }
                }
                Accessible.role: Accessible.StaticText
                Accessible.name: countLabel.text
                Text {
                    id: countLabel
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 9
                    anchors.rightMargin: 9
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    text: pane.formatCountWithSize(
                        paneEngine.is_searching_everywhere
                            ? qsTr("%n result(s)", "", paneEngine.item_count)
                            : qsTr("%n item(s)", "", paneEngine.item_count),
                        paneEngine.directory_size_text,
                        paneEngine.directory_size_state
                    )
                    Accessible.name: text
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
                radius: theme.pillRadius(width, height)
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
                radius: theme.pillRadius(width, height)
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
            onWidthChanged: pane.scheduleVisualRows()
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
                // Wider than the stage: a stroke on its edge would lose its outer half.
                readonly property int bleed: 2
                x: -bleed
                y: -bleed
                width: parent.width + 2 * bleed
                height: parent.height + 2 * bleed
                z: 0
                antialiasing: true
                Connections {
                    target: theme
                    function onCornerRadiusChanged() { selectionCanvas.requestPaint(); }
                }

                Connections {
                    target: pane
                    function onGroupedRowsChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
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
                    target: pane.gridView
                    enabled: pane.selectedCount > 0 && target !== null
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onContentXChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onCellWidthChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onCellHeightChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }
                Connections {
                    target: pane.groupedListView
                    enabled: pane.selectedCount > 0 && target !== null
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onOriginYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }
                Connections {
                    target: pane.listView
                    enabled: pane.selectedCount > 0 && target !== null
                    function onContentYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onOriginYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onYChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onWidthChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onHeightChanged() { if (pane.selectedCount > 0) selectionCanvas.requestPaint(); }
                    function onCountChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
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
                    // A re-sort keeps the count and only moves or rewrites rows.
                    function onDataChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onRowsInserted() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onRowsRemoved() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onSort_byChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onSort_ascendingChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                    function onLayoutChanged() { if (pane.selectedCount > 0) repaintTimer.restart(); }
                }

                // Rows glide to their place after the model changes (add and
                // displaced transitions), so keep painting until they land.
                Timer {
                    id: repaintTimer
                    property int ticks: 0
                    interval: 40
                    repeat: true
                    onRunningChanged: if (running) ticks = 0
                    onTriggered: {
                        selectionCanvas.requestPaint();
                        if (++ticks >= 8)
                            stop();
                    }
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
                    var lv = pane.listView;
                    if (!lv)
                        return { rowH: rowH, pitch: rowH + 3, groups: groups, groupOf: {}, ly: {} };
                    var pitch = rowH + lv.spacing;
                    var groupOf = {};
                    var itemY = {};
                    for (var i = 0; i < visible.length; ++i) {
                        var idx = visible[i];
                        if (groups)
                            groupOf[idx] = groupIndexFor(groups, idx);
                        var del = lv.itemAtIndex(idx);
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
                    var baseOffset = lv.y - lv.contentY;
                    for (var k = 0; k < visible.length; ++k) {
                        var ki = visible[k];
                        var yVal = itemY[ki];
                        if (yVal === undefined)
                            yVal = lv.originY + ki * pitch + (groups && groupOf[ki] >= 0 ? (groupOf[ki] + 1) * 28 : 0);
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

                function ctxRadius() { return theme.scaledRadius(pane.isList() ? 11 : 18); }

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
                    ctx.save();
                    ctx.translate(bleed, bleed);
                    paintBlock(ctx, sel, visible);
                    ctx.restore();
                }

                // Box around the selected items in view that are not in `base`, in
                // the current view's content coordinates, or null.
                function boundsOf(base) {
                    var visible = visibleIndices();
                    var sel = {}, traced = {}, caught = [];
                    for (var i = 0; i < visible.length; ++i) {
                        var idx = visible[i];
                        var path = paneEngine.path_at(idx);
                        traced[idx] = true;
                        sel[idx] = pane.selection[path] === true;
                        if (sel[idx] && !base[path])
                            caught.push(idx);
                    }
                    var view = pane.isList() ? pane.listView : (pane.isGroupedGrid() ? pane.groupedListView : pane.gridView);
                    if (caught.length === 0 || !view)
                        return null;
                    var cols = pane.isList() ? 1 : pane.cols();
                    var listLayout = pane.isList() ? buildListLayout(visible, parseListGroups()) : null;
                    var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
                    for (var k = 0; k < caught.length; ++k) {
                        var g = baseRect(caught[k], sel, cols, traced, listLayout);
                        x0 = Math.min(x0, g.x0);
                        y0 = Math.min(y0, g.y0);
                        x1 = Math.max(x1, g.x1);
                        y1 = Math.max(y1, g.y1);
                    }
                    var dy = view.contentY - (pane.isList() ? view.y : 0);
                    var left = Math.max(1, x0), right = Math.min(view.width - 1, x1);
                    var top = Math.max(view.contentY + 1, y0 + dy);
                    var bottom = Math.min(view.contentY + view.height - 1, y1 + dy);
                    if (right <= left || bottom <= top)
                        return null;
                    return Qt.rect(left + view.contentX, top, right - left, bottom - top);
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
                    // Clip to the view so scrolled-out selections never bleed into
                    // the list header; one pixel of slack keeps edge strokes whole.
                    var area = isList && pane.listView ? pane.listView : stage;
                    var areaX = area === stage ? 0 : area.x, areaY = area === stage ? 0 : area.y;
                    ctx.beginPath();
                    ctx.rect(areaX - 1, areaY - 1, area.width + 2, area.height + 2);
                    ctx.clip();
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
                        var lv = pane.listView;
                        if (!lv)
                            return { x0: 0, x1: 0, y0: 0, y1: 0, up: false, down: false, left: false, right: false };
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
                            x0: 2, x1: lv.width - 2,
                            // Rows are spaced apart: a selected neighbour in the
                            // same group pulls the edge across the gap so the run
                            // is continuous and meets the next row's top exactly.
                            y0: up ? ly : ly + 2,
                            y1: down ? lyMap[idx + 1] : ly + rowH - 2,
                            up: up, down: down, left: false, right: false
                        };
                    }
                    if (pane.isGroupedGrid()) {
                        var glv = pane.groupedListView;
                        var m = pane.groupedFileToVisual[idx];
                        if (!m || !glv) return { x0: 0, x1: 0, y0: 0, y1: 0, up: false, down: false, left: false, right: false };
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
                            y0: Math.round(pane.groupedRowY(m.visualRow) - glv.contentY),
                            y1: Math.round(pane.groupedRowY(m.visualRow) + ch - glv.contentY),
                            up: isUp, down: isDown, left: isLeft, right: isRight
                        };
                    }
                    var gv = pane.gridView;
                    if (!gv) return { x0: 0, x1: 0, y0: 0, y1: 0, up: false, down: false, left: false, right: false };
                    var cw = gv.cellWidth;
                    var ch = gv.cellHeight;
                    var c = idx % cols;
                    var row = Math.floor(idx / cols);
                    var isUp = idx >= cols && on(idx - cols);
                    var isDown = on(idx + cols);
                    var isLeft = c > 0 && on(idx - 1);
                    var isRight = c < cols - 1 && on(idx + 1);
                    // No inset: cells must share their corners so two cells
                    // touching diagonally can be joined by one smooth outline.
                    return {
                        x0: Math.round(c * cw - gv.contentX),
                        x1: Math.round((c + 1) * cw - gv.contentX),
                        y0: Math.round(row * ch - gv.contentY),
                        y1: Math.round((row + 1) * ch - gv.contentY),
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
                        var lv = pane.listView;
                        if (!lv)
                            return out;
                        var rowH = pane.listRowH;
                        var pitch = rowH + lv.spacing;
                        var topY = lv.contentY;
                        var bottomY = topY + lv.height;
                        var first = -1, last = -1;
                        if (lv.height > 0 && lv.width > 0) {
                            var step = Math.max(8, Math.min(20, Math.floor(rowH / 2)));
                            var probeX = Math.min(10, lv.width / 2);
                            var maxScanY = Math.min(bottomY, lv.originY + lv.contentHeight);
                            for (var py = topY; py <= maxScanY; py += step) {
                                var hit = lv.indexAt(probeX, py);
                                if (hit >= 0) {
                                    first = hit;
                                    break;
                                }
                            }
                            if (first >= 0) {
                                for (var py2 = Math.max(topY, maxScanY - 1); py2 >= topY; py2 -= step) {
                                    var hit2 = lv.indexAt(probeX, py2);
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
                                var headerOffset = lv.originY + (g + 1) * 28;
                                var min_i = Math.max(grp.start, Math.floor((topY - pitch - headerOffset) / pitch));
                                var max_i = Math.min(grp.start + grp.count - 1, Math.ceil((bottomY + pitch - headerOffset) / pitch));
                                for (var r = min_i; r <= max_i; ++r)
                                    out.push(r);
                            }
                        } else {
                            var f0 = Math.max(0, Math.floor((topY - lv.originY) / pitch) - 1);
                            var l0 = Math.min(count - 1, Math.ceil((bottomY - lv.originY) / pitch) + 1);
                            for (var u = f0; u <= l0; ++u)
                                out.push(u);
                        }
                        return out;
                    }
                    if (pane.isGroupedGrid()) {
                        var glv = pane.groupedListView;
                        if (!glv)
                            return out;
                        for (var i = 0; i < pane.groupedRows.length; ++i) {
                            var r = pane.groupedRows[i];
                            if (r.isHeader)
                                continue;
                            var rowTop = glv.originY + r.y;
                            if (rowTop + pane.cellH >= glv.contentY - pane.cellH && rowTop <= glv.contentY + height + pane.cellH) {
                                for (var c = 0; c < r.count; ++c)
                                    out.push(r.startIndex + c);
                            }
                        }
                        return out;
                    }
                    var gv = pane.gridView;
                    if (!gv)
                        return out;
                    var cols = pane.cols();
                    var ch = gv.cellHeight;
                    var r0 = Math.max(0, Math.floor(gv.contentY / ch) - 1);
                    var r1 = Math.min(Math.floor((count - 1) / cols), Math.ceil((gv.contentY + height) / ch) + 1);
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
                    width: Math.min(implicitWidth, parent.width - 32)
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                    color: theme.textMuted
                    font.pixelSize: theme.hfs(14)
                    font.family: theme.headerFontFamily
                    font.weight: theme.hfw()
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    visible: searchFurther.visible && paneEngine.is_searching_everywhere && paneEngine.search_shallow
                    text: qsTr("Subfolders on network drives are not searched.")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                }
                RowLayout {
                    id: searchFurther
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 8
                    visible: !pane.pickerMode && paneEngine.error_text.length === 0
                        && (paneEngine.filter_text.length > 0
                            || (paneEngine.is_searching_everywhere && window.searchScope !== "home"))
                    LoafButton {
                        visible: paneEngine.location_kind === "dir"
                        text: qsTr("Search Subfolders")
                        icon: "tree-structure"
                        variant: "tonal"
                        onClicked: { window.setActivePane(pane); window.searchFurther("folder"); }
                    }
                    LoafButton {
                        text: qsTr("Search Everywhere")
                        icon: "globe"
                        variant: "tonal"
                        onClicked: { window.setActivePane(pane); window.searchFurther("home"); }
                    }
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
                onEntered: dragManager.clearHover()
                onDropped: function(drop) {
                    if (dragManager.hoverEngine === paneEngine && dragManager.hoverTarget.length > 0) {
                        drop.accepted = false;
                        return;
                    }
                    if (pane.dropTargetDir().length === 0)
                        return;
                    pane.handleDropOn(drop, pane.dropTargetDir(), emptyDrop);
                }
            }
            Loader {
                id: gridViewLoader
                anchors.fill: parent
                z: 1
                readonly property bool wantActive: !pane.isList() && !pane.isGroupedGrid() && !pane.isBookshelf()
                visible: opacity > 0.01
                opacity: wantActive ? 1.0 : 0.0
                scale: wantActive ? 1.0 : 0.97
                enabled: visible
                readonly property bool wantModel: !pane.closing && (wantActive || visible)
                active: false
                Component.onCompleted: if (wantModel) active = true
                onWantModelChanged: {
                    if (wantModel) {
                        gridViewUnload.stop();
                        active = true;
                    } else if (active) {
                        gridViewUnload.restart();
                    }
                }
                Timer {
                    id: gridViewUnload
                    interval: 80
                    onTriggered: if (!gridViewLoader.wantModel) gridViewLoader.active = false
                }
                onLoaded: if (pane.selectedCount > 0) repaintTimer.restart()
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                sourceComponent: Component {
            GridView {
                id: gridView
                anchors.fill: parent
                clip: true
                cellWidth: pane.cellW
                cellHeight: pane.cellH
                cacheBuffer: theme.lowPower ? 0 : cellHeight
                // Recycle cells that scroll out instead of destroying and rebuilding them.
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: true
                model: gridViewLoader.wantModel ? paneEngine : null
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
                        radius: theme.scaledRadius(3)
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
                RubberBand {
                    id: band
                    parent: gridView.contentItem
                    view: gridView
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
                        band.stretch(sx, sy, mx, my);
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
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: function(mouse) {
                        if (active) {
                            active = false;
                            band.release(sx, sy, selectionCanvas.boundsOf(base));
                            pane.anchorBand(base, pane.bandForward(sx, sy, mouse.x, mouse.y));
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
                    required property string custom_icon
                    required property string type_icon

                    itemIndex: index
                    itemName: name
                    itemPath: path
                    itemIsDir: is_dir
                    itemIsSymlink: is_symlink
                    itemGit: theme.showStatusDots ? (pane.gitFiles[name] || "") : ""
                    itemIcon: icon
                    itemSystemIcon: system_icon
                    itemCustomIcon: custom_icon
                    itemTypeIcon: type_icon
                    itemThumbable: thumbable
                    itemThumbId: thumb_id
                    itemDisplayName: display_name
                    itemStarred: starred
                }
            }
                }
            }

            Loader {
                id: groupedListViewLoader
                anchors.fill: parent
                z: 1
                readonly property bool wantActive: pane.isGroupedGrid()
                visible: opacity > 0.01
                opacity: wantActive ? 1.0 : 0.0
                scale: wantActive ? 1.0 : 0.97
                enabled: visible
                readonly property bool wantModel: !pane.closing && (wantActive || visible)
                active: false
                Component.onCompleted: if (wantModel) active = true
                onWantModelChanged: {
                    if (wantModel) {
                        groupedListViewUnload.stop();
                        active = true;
                    } else if (active) {
                        groupedListViewUnload.restart();
                    }
                }
                Timer {
                    id: groupedListViewUnload
                    interval: 80
                    onTriggered: if (!groupedListViewLoader.wantModel) groupedListViewLoader.active = false
                }
                onLoaded: if (pane.selectedCount > 0) repaintTimer.restart()
                sourceComponent: Component {
            ListView {
                id: groupedListView
                property alias bgMouse: groupedBgMouse
                anchors.fill: parent
                clip: true
                cacheBuffer: theme.lowPower ? 0 : pane.cellH
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: true
                model: groupedListViewLoader.wantModel ? pane.groupedRows : null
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
                        radius: theme.scaledRadius(3)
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

                RubberBand {
                    id: groupedBand
                    parent: groupedListView.contentItem
                    view: groupedListView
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
                        groupedBand.stretch(sx, sy, mx, my);
                        var cw = pane.cellW, ch = pane.cellH;
                        var sel = Object.assign({}, base);
                        for (var i = 0; i < pane.groupedRows.length; ++i) {
                            var r = pane.groupedRows[i];
                            if (r.isHeader)
                                continue;
                            var rowTop = pane.groupedRowY(i);
                            if (y + h > rowTop && y < rowTop + ch) {
                                for (var c = 0; c < r.count; ++c) {
                                    var cardX = c * cw + 4;
                                    var cardY = rowTop + 4;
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
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: function(mouse) {
                        if (active) {
                            active = false;
                            groupedBand.release(sx, sy, selectionCanvas.boundsOf(base));
                            pane.anchorBand(base, pane.bandForward(sx, sy, mouse.x, mouse.y));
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
                            var minY = groupedListView.originY;
                            var maxY = minY + Math.max(0, groupedListView.contentHeight - groupedListView.height);
                            if (my < top + 32 && groupedListView.contentY > minY)
                                groupedListView.contentY = Math.max(minY, groupedListView.contentY - 12);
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
                                font.pixelSize: theme.hfs(12)
                                font.family: theme.headerFontFamily
                                font.weight: theme.hfw()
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
                                    itemCustomIcon: modelData.custom_icon || ""
                                    itemTypeIcon: modelData.type_icon || ""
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
                }
            }

            Loader {
                id: listViewLoader
                anchors.fill: parent
                z: 1
                readonly property bool wantActive: pane.isList()
                visible: opacity > 0.01
                opacity: wantActive ? 1.0 : 0.0
                scale: wantActive ? 1.0 : 0.97
                enabled: visible
                readonly property bool wantModel: !pane.closing && (wantActive || visible)
                active: false
                Component.onCompleted: if (wantModel) active = true
                onWantModelChanged: {
                    if (wantModel) {
                        listViewUnload.stop();
                        active = true;
                    } else if (active) {
                        listViewUnload.restart();
                    }
                }
                Timer {
                    id: listViewUnload
                    interval: 80
                    onTriggered: if (!listViewLoader.wantModel) listViewLoader.active = false
                }
                onLoaded: if (pane.selectedCount > 0) repaintTimer.restart()
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                sourceComponent: Component {
            Item {
                id: listContainer
                anchors.fill: parent
                property alias listView: listView
                property alias bgMouse: listBgMouse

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
                        model: pane.activeHeaderColumns
                        delegate: Item {
                            visible: modelData.fill || pane.width >= 520
                            Layout.fillWidth: modelData.fill
                            Layout.preferredWidth: modelData.fill ? 100 : pane.colWidth(modelData.key)
                            Layout.minimumWidth: modelData.fill ? 100 : 56
                            Layout.fillHeight: true

                            // Edge drag handle on every resizable column. In RTL the
                            // columns are mirrored, so the handle sits on the right
                            // and dragging right widens this column and shrinks Name.
                            Item {
                                visible: !modelData.fill
                                width: 10
                                anchors.left: Qt.application.layoutDirection === Qt.RightToLeft ? undefined : parent.left
                                anchors.right: Qt.application.layoutDirection === Qt.RightToLeft ? parent.right : undefined
                                anchors.leftMargin: Qt.application.layoutDirection === Qt.RightToLeft ? 0 : -11
                                anchors.rightMargin: Qt.application.layoutDirection === Qt.RightToLeft ? -11 : 0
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
                                        var delta = Qt.application.layoutDirection === Qt.RightToLeft
                                            ? mapToGlobal(mouse.x, 0).x - startGlobalX
                                            : startGlobalX - mapToGlobal(mouse.x, 0).x;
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
                                    font.pixelSize: theme.hfs(11)
                                    font.family: theme.headerFontFamily
                                    font.weight: theme.hfw()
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
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                Accessible.role: Accessible.ColumnHeader
                                Accessible.name: modelData.label
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton) {
                                        var p = mapToItem(null, mouse.x, mouse.y);
                                        pane.openHeaderColumnMenu(p.x, p.y);
                                        return;
                                    }
                                    window.viewPrefs.sortBy(modelData.key, modelData.defaultAsc)
                                }
                            }
                        }
                    }
                }
            }

            ListView {
                id: listView
                z: 1
                anchors.top: listHeader.bottom
                anchors.topMargin: 6
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                spacing: 3
                clip: true
                cacheBuffer: theme.lowPower ? 0 : 200
                reuseItems: true
                boundsBehavior: Flickable.StopAtBounds
                model: listViewLoader.wantModel ? paneEngine : null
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
                            font.pixelSize: theme.hfs(12)
                            font.family: theme.headerFontFamily
                            font.weight: theme.hfw()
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
                        radius: theme.scaledRadius(3)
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
                RubberBand {
                    id: listBand
                    parent: listView.contentItem
                    view: listView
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
                        listBand.stretch(sx, sy, mx, my);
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
                        }
                        if (active)
                            updateBand(mouse.x, mouse.y);
                    }
                    onReleased: function(mouse) {
                        if (active) {
                            active = false;
                            listBand.release(sx, sy, selectionCanvas.boundsOf(base));
                            pane.anchorBand(base, pane.bandForward(sx, sy, mouse.x, mouse.y));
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
                    property bool pooled: false

                    function clearFolderHover() {
                        if (listDrop.hoveredPath.length > 0) {
                            dragManager.unhover(listDrop.hoveredPath, paneEngine);
                            listDrop.hoveredPath = "";
                        }
                    }

                    ListView.onPooled: {
                        row.pooled = true;
                        rowMouse.dragging = false;
                        row.clearFolderHover();
                    }
                    ListView.onReused: row.pooled = false
                    onVisibleChanged: {
                        if (!visible) {
                            rowMouse.dragging = false;
                            row.clearFolderHover();
                        }
                    }
                    Component.onDestruction: row.clearFolderHover()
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
                    required property string custom_icon
                    required property string type_icon

                    readonly property bool isSelected: !!pane.selection[path]
                    readonly property bool isCut: !!window.cutSet[path]
                    readonly property string effectiveCustomIcon: custom_icon.length > 0 ? custom_icon : type_icon
                    readonly property var customIcon: effectiveCustomIcon.length > 0 ? JSON.parse(effectiveCustomIcon) : null
                    readonly property bool customGlyph: !!customIcon && customIcon.kind === "glyph" && !isCut
                    readonly property bool customTheme: !!customIcon && customIcon.kind === "theme" && !isCut
                    readonly property bool isDropTarget: listDrop.containsDrag
                    readonly property bool hasThumb: theme.showThumbnails && thumbable && listThumb.status === Image.Ready && (listThumb.implicitWidth > 1 || listThumb.implicitHeight > 1)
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

                    // Selected rows need a real fill, not just bold text: in
                    // light themes secondaryContainerFg is too close to
                    // textMain to signal bulk/keyboard selection on its own.
                    // Inset past the outline painted behind, so it isn't covered.
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 3
                        radius: theme.radiusM
                        color: theme.secondaryContainer
                        visible: row.isSelected
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10
                            opacity: (row.name.startsWith(".") || pane.gitFiles[row.name] === "I") && !row.isCut
                                && pane.renamingPath !== row.path ? 0.75 : 1.0

                            Item {
                                width: 22; height: 22
                                Layout.alignment: Qt.AlignVCenter

                                LoafIcon {
                                    visible: !row.hasThumb && !row.customTheme && (theme.iconSource === "phosphor" || row.customGlyph)
                                    anchors.centerIn: parent
                                    name: row.customGlyph ? row.customIcon.name
                                        : (row.isCut ? (row.is_dir ? "folder-dashed" : "file-dashed") : (row.icon || "file"))
                                    keepGlyph: row.customGlyph
                                    weight: row.customGlyph ? (row.customIcon.weight || "") : ""
                                    size: 18
                                    color: row.customGlyph && row.customIcon.color ? row.customIcon.color
                                        : row.isSelected ? theme.secondaryContainerFg
                                        : (theme.tintIcon(row.is_dir) ? theme.iconColorValue : theme.textMain)
                                }
                                Image {
                                    visible: !row.hasThumb && !row.customGlyph && (theme.iconSource !== "phosphor" || row.customTheme)
                                    anchors.centerIn: parent
                                    source: row.customTheme ? window.systemIcon(row.customIcon.name)
                                        : theme.iconSource !== "phosphor" ? window.systemIcon(row.system_icon) : ""
                                    width: 18; height: 18
                                    sourceSize.width: 36; sourceSize.height: 36
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                }
                                Rectangle {
                                    anchors.fill: parent
                                    visible: row.hasThumb
                                    radius: theme.scaledRadius(6)
                                    color: theme.thumbnailMask(row.path) < 0 ? theme.surfaceContainerHigh : "transparent"
                                    clip: true
                                    Image {
                                        id: listThumb
                                        anchors.fill: parent
                                        source: theme.showThumbnails && row.thumbable && row.thumb_id.length > 0 ? ("image://thumb/" + row.thumb_id + theme.thumbnailSuffix(row.path, true)) : ""
                                        fillMode: Image.PreserveAspectCrop
                                        // A shape needs more pixels than a rounded square to keep its edge clean.
                                        readonly property int side: theme.thumbnailMask(row.path) < 0 ? 24 : 44
                                        sourceSize: Qt.size(side, side)
                                        asynchronous: true
                                        cache: false
                                    }
                                }
                                Rectangle {
                                    id: gitDot
                                    readonly property string letter: theme.showStatusDots ? (pane.gitFiles[row.name] || "") : ""
                                    visible: letter.length > 0 && letter !== "I"
                                    width: 10; height: 10; radius: 5
                                    color: pane.gitBadgeColor(letter)
                                    border.color: letter === "A" ? theme.primary : theme.surfaceContainer
                                    border.width: 1.5
                                    anchors.top: parent.top
                                    anchors.right: parent.right
                                    HoverHandler {
                                        id: gitDotHover
                                        onHoveredChanged: {
                                            if (typeof tooltip === "undefined")
                                                return;
                                            if (hovered)
                                                tooltip.show(gitDot, pane.gitBadgeTip(gitDot.letter));
                                            else
                                                tooltip.hide(gitDot);
                                        }
                                    }
                                }
                                Rectangle {
                                    visible: row.is_symlink
                                    width: 10; height: 10; radius: theme.scaledRadius(5)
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
                                            id: fileNameText
                                            Layout.fillWidth: true
                                            readonly property string shownName: theme.displayName(paneEngine.is_searching_everywhere ? (row.display_name || row.name) : row.name, row.is_dir)
                                            readonly property string elidedName: nativeBridge.elideFileName(shownName, font, width, 1, row.is_dir || !theme.showExtensions)
                                            text: elidedName
                                            textFormat: Text.PlainText
                                            color: row.isSelected ? theme.secondaryContainerFg : theme.textMain
                                            font.pixelSize: theme.fs(13)
                                            font.bold: row.is_dir || row.isSelected
                                            font.weight: theme.fw(row.is_dir || row.isSelected)
                                            font.family: theme.fontFamily
                                            elide: Text.ElideRight
                                            verticalAlignment: Text.AlignVCenter

                                            MouseArea {
                                                anchors.fill: parent
                                                acceptedButtons: Qt.NoButton
                                                hoverEnabled: true
                                                onEntered: if ((fileNameText.truncated || fileNameText.elidedName !== fileNameText.shownName) && typeof tooltip !== "undefined") tooltip.show(fileNameText, fileNameText.shownName)
                                                onExited: if (typeof tooltip !== "undefined") tooltip.hide(fileNameText)
                                            }
                                        }
                                        Text {
                                            // Where search / recent / trash items live.
                                            visible: row.detail.length > 0
                                            Layout.fillWidth: true
                                            text: row.detail
                                            color: theme.textMuted
                                            font.pixelSize: theme.fs(12)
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

                        Repeater {
                            model: pane.visibleColumnKeys
                            delegate: Text {
                                required property string modelData
                                readonly property var colDef: pane.findColumnDef(modelData)
                                visible: pane.width >= 520 && colDef !== null
                                Layout.preferredWidth: colDef ? pane.colWidth(modelData) : 100
                                Layout.minimumWidth: 56
                                text: {
                                    var _rev = paneEngine.meta_revision;
                                    if (modelData === "modified")
                                        return theme.relativeTime(row.modified);
                                    if (modelData === "type")
                                        return theme.categoryName(row.category);
                                    if (modelData === "size")
                                        return row.size_str;
                                    return paneEngine.entry_meta(row.path, modelData);
                                }
                                color: row.isSelected
                                       ? theme.secondaryContainerFg
                                       : (modelData === "type" ? theme.outlineAlpha(theme.outline) : theme.textMuted)
                                font.pixelSize: theme.fs(11)
                                elide: Text.ElideRight
                            }
                        }
                    }

                    DropArea {
                        id: listDrop
                        property string hoveredPath: ""

                        anchors.fill: parent
                        enabled: !row.pooled && row.is_dir && row.path.length > 0 && !paneEngine.read_only
                        keys: ["text/uri-list"]
                        onEntered: function(drag) {
                            hoveredPath = row.path;
                            dragManager.hover(row.path, paneEngine, drag);
                        }
                        onPositionChanged: function(drag) {
                            if (hoveredPath !== row.path)
                                hoveredPath = row.path;
                            dragManager.hover(row.path, paneEngine, drag);
                        }
                        onExited: row.clearFolderHover()
                        onDropped: function(drop) {
                            hoveredPath = "";
                            pane.handleDropOn(drop, row.path, row);
                        }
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
                        onReleased: if (dragging) { dragManager.cancelPending(); dragging = false; }
                        onCanceled: if (dragging) { dragManager.cancelPending(); dragging = false; }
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
                                window.closeContextMenu();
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
                                radius: theme.pillRadius(width, height)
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
                                    itemCustomIcon: modelData.custom_icon || ""
                                    itemTypeIcon: modelData.type_icon || ""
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
                        radius: theme.scaledRadius(3)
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
                    readonly property string shelfTitle: (modelData.name || "").length > 0 ? modelData.name
                        : qsTr("Library")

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
                                name: "game-controller"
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
                        height: 8 + Math.round(pane.discWidth * 1.5) + 46 + 4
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
                                coverWidth: pane.discWidth
                                property var modelData: discCell.modelData
                                itemSource: modelData.source || ""
                                artMode: pane.coversWork ? pane.bookshelfArt : "icon"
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

    Loader {
        id: headerColumnMenuLoader
        active: false
        sourceComponent: Component {
            LoafMenu {
                id: headerColumnMenu
                parent: Overlay.overlay
                model: []
                menuMinWidth: 210
            }
        }
        Connections { target: headerColumnMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { headerColumnMenuUnload.restart(); } }
        Timer { id: headerColumnMenuUnload; interval: 1500; onTriggered: if (headerColumnMenuLoader.item && !headerColumnMenuLoader.item.visible) headerColumnMenuLoader.active = false }
    }

    Loader {
        id: columnPickerDialogLoader
        active: false
        sourceComponent: Component {
            LoafDialog {
                id: columnPickerDialog
                title: qsTr("Choose Details")
                dialogWidth: 440
                property string filterText: ""
                property string activeCat: "All"

                onOpened: {
                    filterText = "";
                    activeCat = "All";
                }

                LoafTextField {
                    Layout.fillWidth: true
                    placeholderText: qsTr("Search attributes (e.g. ISO, Camera ID, Duration)…")
                    text: columnPickerDialog.filterText
                    onTextChanged: columnPickerDialog.filterText = text
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: 6
                    Repeater {
                        model: ["All", "Basic", "File System", "Camera & Photo", "Audio & Video", "Document"]
                        delegate: LoafButton {
                            required property string modelData
                            text: modelData
                            variant: columnPickerDialog.activeCat === modelData ? "filled" : "tonal"
                            onClicked: columnPickerDialog.activeCat = modelData
                        }
                    }
                }

                ListView {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 300
                    clip: true
                    spacing: 2
                    model: {
                        var q = columnPickerDialog.filterText.trim().toLowerCase();
                        var cat = columnPickerDialog.activeCat;
                        return pane.allOptionalColumns.filter(function(c) {
                            if (cat !== "All" && c.category !== cat)
                                return false;
                            if (q.length > 0 && c.label.toLowerCase().indexOf(q) === -1 && c.key.toLowerCase().indexOf(q) === -1)
                                return false;
                            return true;
                        });
                    }
                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool isOn: pane.visibleColumnKeys.indexOf(modelData.key) !== -1
                        width: ListView.view.width
                        height: 34
                        radius: theme.radiusM
                        color: colRowMouse.containsMouse ? theme.hoverOverlay : "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 10
                            LoafIcon {
                                name: isOn ? "check-square" : "square"
                                size: 16
                                color: isOn ? theme.primary : theme.textMuted
                            }
                            Text {
                                text: modelData.label
                                color: theme.textMain
                                font.pixelSize: theme.fs(12)
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            Text {
                                text: modelData.category
                                color: theme.textMuted
                                font.pixelSize: theme.fs(10)
                            }
                        }
                        MouseArea {
                            id: colRowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: pane.toggleColumn(modelData.key)
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    LoafButton {
                        text: qsTr("Reset Defaults")
                        variant: "ghost"
                        onClicked: pane.resetColumns()
                    }
                    Item { Layout.fillWidth: true }
                    LoafButton {
                        text: qsTr("Done")
                        variant: "filled"
                        onClicked: columnPickerDialog.close()
                    }
                }
            }
        }
        Connections { target: columnPickerDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { columnPickerUnload.restart(); } }
        Timer { id: columnPickerUnload; interval: 1500; onTriggered: if (columnPickerDialogLoader.item && !columnPickerDialogLoader.item.visible) columnPickerDialogLoader.active = false }
    }
}
