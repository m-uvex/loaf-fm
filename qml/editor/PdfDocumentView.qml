import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import app.loaf

// PDF tab: every page, fitted to the view, with zoom. Edit adds text,
// drawing, highlights and shapes, changes the text and pictures already there,
// and turns or deletes pages. Pages are rendered by the backend (pdftoppm) on
// demand and cached.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: history.dirty
    readonly property string path: file.path || ""
    readonly property var sizes: file.page_sizes || []
    property bool editing: false
    property int pagesAcross: 1 // as chosen
    readonly property int perRow: sizes.length > 1 ? pagesAcross : 1 // pages side by side
    property int leaving: 0     // page that shrinks away before it is deleted
    property var drawn: ({})    // page -> its last picture
    property real zoom: 1.0 // 1 = the whole page fits
    property int rev: 0     // bumped when the file was written
    property var pageList: []
    property var rows: []    // pageList in groups of perRow
    property var infos: ({}) // page -> { elements, items }, once read
    property bool opened: false // Edit was used, so saved markup is live
    property int editPage: 0
    signal flushText()

    readonly property var markup: history.value.items || ({})
    readonly property var turns: history.value.turns || ({})
    readonly property var changes: history.value.els || ({})

    onEditingChanged: if (editing) opened = true
    onPerRowChanged: { var n = currentPage; updatePages(); showPage(n); }

    // Markup on a page: as edited, or as saved in the file.
    function itemsOf(n) { return markup[n] || (opened && infos[n] ? infos[n].items : []); }
    function setInfo(n, info) {
        var next = Object.assign({}, infos);
        next[n] = info;
        infos = next;
    }
    // Pages with live edits are drawn from an edited copy.
    function pageImage(n, w) {
        var edits = Object.keys(changes[n] || {}).map(function(k) { return root.changes[n][k]; });
        var live = markup[n] !== undefined || (opened && infos[n] && infos[n].items.length > 0);
        return edits.length > 0 || live ? core.pdf_preview(path, n, JSON.stringify(edits), w) : core.document_page(path, n, w);
    }

    EditHistory { id: history; onValueChanged: root.updatePages() }

    function load(f) {
        file = f;
        infos = {};
        drawn = {};
        opened = editing;
        history.reset({ items: {}, els: {}, turns: {}, gone: [] });
        updatePages();
    }
    function focusEditor() { pages.forceActiveFocus(); }
    function reload() {
        load(JSON.parse(core.editor_open(path)));
        rev++;
    }

    // ---- saving ----
    function edits() {
        var v = history.value, out = [];
        for (var n = 1; n <= sizes.length; ++n) {
            var gone = v.gone.indexOf(n) >= 0;
            var turn = v.turns[n] || 0, els = v.els[n] || {};
            var edit = { page: n, w: sizes[n - 1][0], h: sizes[n - 1][1], rotate: turn, "delete": gone };
            edit.elements = Object.keys(els).map(function(k) { return els[k]; });
            if (v.items[n] !== undefined) edit.items = v.items[n];
            if (gone || edit.items !== undefined || edit.elements.length > 0 || turn !== 0)
                out.push(edit);
        }
        return JSON.stringify(out);
    }
    function save() {
        flushText();
        if (!dirty) return true;
        if (core.editor_mtime(path) !== file.mtime_ns) {
            window.toast("error", qsTr("Another app changed this file. Save a copy instead."));
            return false;
        }
        var error = core.save_pdf(path, path, edits());
        if (error.length > 0) {
            window.toast("error", qsTr("Couldn't save: %1").arg(error));
            return false;
        }
        reload();
        return true;
    }
    function saveCopy() {
        flushText();
        var dest = core.edited_name(path, "pdf");
        var error = core.save_pdf(path, dest, edits());
        if (error.length > 0) {
            window.toast("error", qsTr("Couldn't save: %1").arg(error));
            return;
        }
        history.markSaved();
        window.toast("success", qsTr("Saved %1").arg(dest.split("/").pop()));
    }

    // ---- edits ----
    function setItems(n, items) {
        var v = history.edit();
        v.items[n] = items;
        history.push(v);
    }
    function setElement(n, number, change) {
        var v = history.edit();
        if (!v.els[n]) v.els[n] = {};
        v.els[n][number] = change;
        history.push(v);
    }
    function turnPage(n) {
        flushText();
        var v = history.edit();
        v.turns[n] = ((v.turns[n] || 0) + 1) % 4;
        if (v.turns[n] === 0) delete v.turns[n];
        history.push(v);
    }
    function deletePage(n) {
        flushText();
        if (pageList.length < 2 || leaving) return;
        leaving = n;
        goodbye.restart();
    }
    Timer {
        id: goodbye
        interval: theme.animate ? 240 : 1
        onTriggered: {
            var v = history.edit();
            v.gone.push(root.leaving);
            history.push(v);
            root.leaving = 0;
        }
    }
    // Only a different set of pages resets the list and its scroll position.
    function updatePages() {
        var gone = history.value.gone || [], next = [];
        for (var n = 1; n <= sizes.length; ++n) if (gone.indexOf(n) < 0) next.push(n);
        var groups = [];
        for (var i = 0; i < next.length; i += perRow) groups.push(next.slice(i, i + perRow));
        if (JSON.stringify(groups) === JSON.stringify(rows)) return;
        var y = pages.contentY - pages.originY;
        pageList = next;
        rows = groups;
        pages.forceLayout();
        pages.contentY = pages.originY + Math.max(0, Math.min(pages.contentHeight - pages.height, y));
    }

    // ---- layout ----
    // Width / height of a page as shown.
    function aspectOf(n) {
        var s = sizes[n - 1] || [595, 842];
        var a = s[0] / Math.max(1, s[1]);
        return (turns[n] || 0) % 2 ? 1 / a : a;
    }
    readonly property real pageGap: 12
    function widthFor(aspect) { return Math.min((pages.width - pageGap * (perRow - 1)) / perRow, pages.height * aspect); }
    function fittedWidth(n) { return widthFor(aspectOf(n)); }
    function showPage(n) {
        for (var i = 0; i < rows.length; ++i)
            if (rows[i].indexOf(n) >= 0) pages.positionViewAtIndex(i, ListView.Beginning);
    }
    readonly property int currentIndex: {
        var _ = pages.contentHeight;
        var i = pages.indexAt(pages.contentWidth / 2, pages.contentY + pages.height / 2);
        return i >= 0 ? i : Math.max(0, pages.indexAt(pages.contentWidth / 2, pages.contentY + pages.height / 2 - 20));
    }
    // The page last worked on, or the first one in view.
    readonly property int currentPage: {
        var row = rows[currentIndex] || [];
        return editing && row.indexOf(editPage) >= 0 ? editPage : (row[0] || 1);
    }

    // Zooms around a point of the view, keeping what is under it in place.
    function zoomTo(z, mx, my) {
        if (mx === undefined) { mx = pages.width / 2; my = pages.height / 2; }
        var i = pages.indexAt(pages.contentWidth / 2, pages.contentY + my);
        if (i < 0) i = currentIndex;
        var item = pages.itemAtIndex(i);
        var fy = item ? (pages.contentY + my - item.y) / item.height : 0;
        var fx = (pages.contentX + mx) / Math.max(1, pages.contentWidth);
        zoom = Math.max(0.25, Math.min(6, z));
        settle(i, fx, fy, mx, my);
    }
    function settle(i, fx, fy, mx, my) {
        pages.forceLayout();
        pages.positionViewAtIndex(i, ListView.Beginning);
        var item = pages.itemAtIndex(i);
        if (item) {
            var top = pages.originY, bottom = Math.max(top, pages.originY + pages.contentHeight - pages.height);
            pages.contentY = Math.max(top, Math.min(bottom, item.y + fy * item.height - my));
        }
        pages.contentX = Math.max(0, Math.min(pages.contentWidth - pages.width, fx * pages.contentWidth - mx));
    }
    function fit() {
        var i = currentIndex;
        zoom = 1;
        settle(i, 0.5, 0, pages.width / 2, 0);
    }

    Shortcut { enabled: root.active; sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: root.zoomTo(root.zoom * 1.25) }
    Shortcut { enabled: root.active; sequence: StandardKey.ZoomOut; onActivated: root.zoomTo(root.zoom / 1.25) }
    Shortcut { enabled: root.active; sequence: "Ctrl+0"; onActivated: root.fit() }
    Shortcut { enabled: root.active && root.dirty; sequence: StandardKey.Save; onActivated: root.save() }
    Shortcut { enabled: root.active && history.canUndo; sequence: StandardKey.Undo; onActivated: history.undo() }
    Shortcut { enabled: root.active && history.canRedo; sequences: ["Ctrl+Shift+Z", "Ctrl+Y"]; onActivated: history.redo() }
    Connections {
        target: nativeBridge
        enabled: root.active
        function onCtrlScroll(delta) {
            if (hover.hovered)
                root.zoomTo(root.zoom * (delta > 0 ? 1.15 : 1 / 1.15), hover.point.position.x - pages.x, hover.point.position.y - pages.y);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "file-pdf"
            title: root.file.name || ""
            dirty: root.dirty
            subtitle: root.pageList.length > 0
                ? qsTr("Page %1 of %2").arg(root.pageList.indexOf(root.currentPage) + 1).arg(root.pageList.length)
                : qsTr("No pages (is poppler-utils installed?)")
            ToolGroup {
                visible: root.editing || root.dirty
                TopIconButton { iconName: "arrow-counter-clockwise"; accessibleName: qsTr("Undo"); enabled: history.canUndo; onClicked: history.undo() }
                TopIconButton { iconName: "arrow-clockwise"; accessibleName: qsTr("Redo"); enabled: history.canRedo; onClicked: history.redo() }
            }
            LoafSegmented {
                visible: root.sizes.length > 1
                Layout.preferredWidth: 96
                Layout.maximumWidth: 96
                segmentWidth: 47
                iconOnly: true
                options: [{ value: 1, label: qsTr("Single page"), icon: "file-text" }, { value: 2, label: qsTr("Two pages"), icon: "book-open" }]
                value: root.perRow
                onSelected: function(v) { root.pagesAcross = v; root.fit(); }
            }
            ZoomGroup {
                zoom: root.zoom
                onZoomOut: root.zoomTo(root.zoom / 1.25)
                onZoomIn: root.zoomTo(root.zoom * 1.25)
                onReset: root.fit()
            }
            ToolGroup { TopIconButton { iconName: "arrow-square-out"; accessibleName: qsTr("Open in Another App"); onClicked: core.open_outside(root.path) } }
            LoafButton { visible: root.dirty; text: qsTr("Save a Copy"); variant: "text"; onClicked: root.saveCopy() }
            LoafButton {
                visible: root.editing || root.dirty
                text: qsTr("Save")
                icon: "floppy-disk"
                variant: "filled"
                enabled: root.dirty && !root.file.read_only
                onClicked: root.save()
            }
            LoafButton {
                visible: root.pageList.length > 0
                text: root.editing ? qsTr("Done") : qsTr("Edit")
                icon: root.editing ? "check" : "pencil-simple"
                variant: "tonal"
                onClicked: { root.flushText(); root.editing = !root.editing; }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainer
            clip: true

            ListView {
                id: pages
                anchors.fill: parent
                anchors.margins: 12
                // The toolbar gets its own room below the page.
                anchors.bottomMargin: root.editing ? 84 : 12
                spacing: 12
                model: root.rows
                cacheBuffer: 1600
                focus: true
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.AutoFlickIfNeeded
                highlightFollowsCurrentItem: false
                interactive: !root.editing || bar.tool === "select"
                contentWidth: Math.max(width, widest * root.zoom + root.pageGap * (root.perRow - 1))
                readonly property real widest: {
                    var w = 0;
                    for (var i = 0; i < root.rows.length; ++i)
                        w = Math.max(w, root.rows[i].reduce(function(sum, n) { return sum + root.fittedWidth(n); }, 0));
                    return w;
                }
                ScrollBar.vertical: ScrollBar {}
                ScrollBar.horizontal: ScrollBar { policy: pages.contentWidth > pages.width + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                Keys.onPressed: function(e) {
                    var top = originY, bottom = Math.max(top, originY + contentHeight - height);
                    if (e.key === Qt.Key_PageDown || e.key === Qt.Key_Space) contentY = Math.min(bottom, contentY + height * 0.9);
                    else if (e.key === Qt.Key_PageUp) contentY = Math.max(top, contentY - height * 0.9);
                    else if (e.key === Qt.Key_Home) positionViewAtBeginning();
                    else if (e.key === Qt.Key_End) positionViewAtEnd();
                    else return;
                    e.accepted = true;
                }

                delegate: Item {
                    id: rowItem
                    required property int index
                    required property var modelData
                    width: pages.contentWidth
                    height: line.height

                    Row {
                        id: line
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: root.pageGap
                        Repeater {
                            model: rowItem.modelData
                            Item {
                                id: pageItem
                                required property int modelData
                                readonly property int number: modelData
                                readonly property int turn: root.turns[number] || 0
                                readonly property real pageW: root.fittedWidth(number) * root.zoom
                                readonly property real pageH: pageW / root.aspectOf(number)
                                width: pageW
                                height: leaving ? 0 : pageH
                                Behavior on height { enabled: theme.animate && (turning.running || pageItem.leaving); NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

                                // Turned at once, then swung over from how it was.
                                readonly property bool leaving: root.leaving === number
                                property int lastTurn: 0
                                property bool ready: false
                                property real lag: 0
                                property real spin: 0
                                property real grown: 1
                                Component.onCompleted: { lastTurn = turn; ready = true; }
                                onTurnChanged: {
                                    var by = (turn - lastTurn + 5) % 4 - 1;
                                    lastTurn = turn;
                                    if (!ready || !by || !theme.animate) return;
                                    var aspect = root.aspectOf(number);
                                    spin = -90 * by;
                                    grown = by % 2 ? root.widthFor(1 / aspect) / (root.widthFor(aspect) / aspect) : 1;
                                    lag = 1;
                                    turning.restart();
                                }
                                NumberAnimation { id: turning; target: pageItem; property: "lag"; from: 1; to: 0; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }

                                Rectangle {
                                    id: sheet
                                    anchors.centerIn: parent
                                    width: pageItem.turn % 2 ? pageItem.pageH : pageItem.pageW
                                    height: pageItem.turn % 2 ? pageItem.pageW : pageItem.pageH
                                    rotation: pageItem.turn * 90 + pageItem.spin * pageItem.lag
                                    scale: (pageItem.leaving ? 0.6 : 1) * (1 + (pageItem.grown - 1) * pageItem.lag)
                                    opacity: pageItem.leaving ? 0 : 1
                                    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                                    Behavior on scale { enabled: theme.animate && pageItem.leaving; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                                    color: "white"

                                    readonly property int renderWidth: Math.min(3600, Math.ceil(Math.max(400, width * Screen.devicePixelRatio) / 200) * 200)
                                    property int tries: 0
                                    function poll() {
                                        var info = root.infos[pageItem.number];
                                        if (root.opened && info === undefined) {
                                            var text = core.pdf_page_info(root.path, pageItem.number);
                                            if (text.length > 0) root.setInfo(pageItem.number, JSON.parse(text));
                                            else retry.start();
                                        }
                                        var p = root.pageImage(pageItem.number, renderWidth);
                                        if (p.length > 0) next.source = "file://" + p.split("/").map(encodeURIComponent).join("/");
                                        else if (++tries < 120) retry.start(); // give up after ~30 s
                                    }
                                    function refresh() { tries = 0; settleTimer.restart(); }
                                    onRenderWidthChanged: refresh()
                                    Component.onCompleted: {
                                        // Straight back in after the list changed.
                                        if (root.drawn[pageItem.number]) {
                                            img.asynchronous = false;
                                            img.source = root.drawn[pageItem.number];
                                            img.asynchronous = true;
                                        }
                                        poll();
                                    }
                                    Timer { id: retry; interval: 250; onTriggered: sheet.poll() }
                                    // One render once zooming stops, not one per step.
                                    Timer { id: settleTimer; interval: 180; onTriggered: sheet.poll() }
                                    Connections { target: root; function onRevChanged() { sheet.tries = 0; sheet.poll(); } }
                                    // Edits that change the page's own picture.
                                    readonly property string look: JSON.stringify(root.changes[pageItem.number] || {})
                                        + (root.markup[pageItem.number] !== undefined) + root.opened + (root.infos[pageItem.number] !== undefined)
                                    onLookChanged: { tries = 0; poll(); }

                                    Image {
                                        id: img
                                        anchors.fill: parent
                                        asynchronous: true
                                        smooth: true
                                        mipmap: true
                                    }
                                    // Loads the sharper render out of sight, so the page
                                    // never flashes empty.
                                    Image {
                                        id: next
                                        visible: false
                                        asynchronous: true
                                        onStatusChanged: if (status === Image.Ready) { img.source = source; root.drawn[pageItem.number] = source; existing.waiting = false; }
                                    }
                                    LoafShapeLoader {
                                        anchors.centerIn: parent
                                        visible: img.status !== Image.Ready && img.source.toString() === ""
                                    }
                                    PdfElements {
                                        id: existing
                                        anchors.fill: parent
                                        elements: (root.infos[pageItem.number] || {}).elements || []
                                        edits: root.changes[pageItem.number] || ({})
                                        picture: img
                                        active: root.editing && bar.tool === "select"
                                        current: root.editPage === pageItem.number
                                        onTouched: { root.editPage = pageItem.number; layer.selected = -1; }
                                        onChanged: function(number, edit) { waiting = true; root.setElement(pageItem.number, number, edit); }
                                        Connections { target: root; function onFlushText() { existing.finishText(); } }
                                        Shortcut {
                                            enabled: root.active && existing.selected >= 0 && !existing.typing
                                            sequences: [StandardKey.Delete, "Backspace"]
                                            onActivated: existing.deleteSelected()
                                        }
                                    }
                                    AnnotationLayer {
                                        id: layer
                                        turn: pageItem.turn
                                        anchors.fill: parent
                                        items: root.itemsOf(pageItem.number)
                                        tool: root.editing ? bar.tool : ""
                                        inkColor: bar.inkColor
                                        strokeWidth: bar.strokeWidth
                                        fontSize: bar.fontSize
                                        current: root.editPage === pageItem.number
                                        onTouched: { root.editPage = pageItem.number; pages.currentIndex = rowItem.index; }
                                        onSelectedChanged: if (selected >= 0) existing.selected = -1
                                        onPointerAt: function(x, y) { existing.hover(x, y); }
                                        overOther: existing.hovered >= 0
                                        onEdited: function(items) { root.setItems(pageItem.number, items); }
                                        Connections { target: root; function onFlushText() { layer.finishText(); } }
                                        Shortcut {
                                            enabled: root.active && layer.selected >= 0
                                            sequences: [StandardKey.Delete, "Backspace"]
                                            onActivated: layer.deleteSelected()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            HoverHandler { id: hover }
            PinchHandler {
                target: null
                enabled: root.active && theme.gesturePinch === "zoom"
                property real from: 1
                onActiveChanged: if (active) from = root.zoom
                onActiveScaleChanged: if (active) root.zoomTo(from * activeScale, centroid.position.x - pages.x, centroid.position.y - pages.y)
            }

            AnnotationBar {
                id: bar
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                shown: root.editing
                TopIconButton { iconName: "arrows-clockwise"; accessibleName: qsTr("Rotate Page %1").arg(root.pageList.indexOf(root.currentPage) + 1); onClicked: root.turnPage(root.currentPage) }
                TopIconButton { iconName: "trash"; accessibleName: qsTr("Delete Page %1").arg(root.pageList.indexOf(root.currentPage) + 1); enabled: root.pageList.length > 1; onClicked: root.deletePage(root.currentPage) }
            }
        }
    }
}
