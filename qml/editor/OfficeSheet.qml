import QtQuick
import QtQuick.Controls
import app.loaf

// A workbook, one sheet at a time: every cell of the table is a rounded tile
// under fixed headers. Cells can be selected and copied. Only the cells on
// screen exist.
FocusScope {
    id: root

    property var sheets: []
    property real zoom: 1
    property bool compact: false
    property bool active: true
    property int sheetIndex: 0
    readonly property alias flick: grid
    readonly property var sheet: sheets[sheetIndex] || { rows: [], widths: [], columns: 0 }

    readonly property real rowHeight: Math.round(36 * zoom)
    readonly property real headHeight: Math.round(32 * zoom)
    readonly property real gap: 3
    readonly property real corner: Math.min(theme.radiusM, 10) * Math.min(1.4, zoom)
    readonly property real gutter: Math.round((20 + 9 * String(rowCount).length) * Math.max(0.8, zoom))
    // An empty margin around the data, so a small table still looks like a sheet.
    readonly property int rowCount: Math.max(sheet.rows.length + 2, 40)
    readonly property int columnCount: Math.max(sheet.columns + 1, 26)
    // Left edge of every column, and the end of the last.
    readonly property var edges: {
        var out = [0];
        for (var i = 0; i < columnCount; ++i) {
            var w = sheet.widths[i];
            out.push(out[i] + Math.round(((w === undefined ? 80 : w) + 14) * zoom));
        }
        return out;
    }
    function columnAt(x) {
        var lo = 0, hi = columnCount - 1;
        while (lo < hi) {
            var mid = (lo + hi + 1) >> 1;
            if (edges[mid] <= x) lo = mid; else hi = mid - 1;
        }
        return lo;
    }
    readonly property int firstColumn: columnAt(grid.contentX)
    readonly property int lastColumn: columnAt(grid.contentX + grid.width)
    // Fills are picked for white paper: on a dark theme they keep their hue
    // and go down to where the rest of the window is.
    function fillColor(value) {
        var c = Qt.color(value);
        if (!theme.isDark) return c;
        if (c.hslSaturation < 0.12 || c.hslLightness < 0.2) return theme.surfaceContainerHighest;
        return Qt.hsla(Math.max(0, c.hslHue), Math.min(0.55, c.hslSaturation * 0.6), c.hslLightness > 0.8 ? 0.24 : 0.36, 1);
    }
    function letters(c) {
        var s = "";
        for (c += 1; c > 0; c = Math.floor((c - 1) / 26)) s = String.fromCharCode(65 + (c - 1) % 26) + s;
        return s;
    }

    // ---- selection ----
    property int fromRow: -1
    property int fromColumn: -1
    property int toRow: -1
    property int toColumn: -1
    readonly property int topRow: Math.min(fromRow, toRow)
    readonly property int bottomRow: Math.max(fromRow, toRow)
    readonly property int leftColumn: Math.min(fromColumn, toColumn)
    readonly property int rightColumn: Math.max(fromColumn, toColumn)
    function cellAt(r, c) {
        var row = sheet.rows[r] || [];
        for (var i = 0; i < row.length; ++i) if (row[i].c === c) return row[i];
        return null;
    }
    readonly property var here: fromRow >= 0 ? cellAt(fromRow, fromColumn) : null
    function select(r, c, extend) {
        r = Math.max(0, Math.min(rowCount - 1, r));
        c = Math.max(0, Math.min(columnCount - 1, c));
        if (!extend) { fromRow = r; fromColumn = c; }
        toRow = r;
        toColumn = c;
        grid.positionViewAtIndex(r, ListView.Contain);
        if (edges[c] < grid.contentX) grid.contentX = edges[c];
        else if (edges[c + 1] > grid.contentX + grid.width) grid.contentX = Math.min(edges[c], edges[c + 1] - grid.width);
    }
    function copy() {
        if (fromRow < 0) return;
        var lines = [];
        for (var r = topRow; r <= Math.min(bottomRow, sheet.rows.length - 1); ++r) {
            var row = sheet.rows[r], cells = [];
            for (var c = leftColumn; c <= rightColumn; ++c) cells.push("");
            row.forEach(function(x) { if (x.c >= leftColumn && x.c <= rightColumn) cells[x.c - leftColumn] = x.t; });
            lines.push(cells.join("\t"));
        }
        nativeBridge.setClipboardText(lines.join("\n"));
    }
    onSheetIndexChanged: { fromRow = -1; toRow = -1; grid.contentX = 0; grid.positionViewAtBeginning(); }

    Keys.onPressed: function(e) {
        if (root.compact && !(e.modifiers & Qt.ControlModifier)) return;
        if (e.matches(StandardKey.Copy)) root.copy();
        else if (e.matches(StandardKey.SelectAll)) {
            root.fromRow = 0; root.fromColumn = 0;
            root.toRow = Math.max(0, root.sheet.rows.length - 1); root.toColumn = Math.max(0, root.sheet.columns - 1);
        } else {
            var step = ({ [Qt.Key_Up]: [-1, 0], [Qt.Key_Down]: [1, 0], [Qt.Key_Left]: [0, -1], [Qt.Key_Right]: [0, 1],
                      [Qt.Key_PageUp]: [-20, 0], [Qt.Key_PageDown]: [20, 0], [Qt.Key_Tab]: [0, 1] })[e.key];
            if (!step) return;
            root.select(Math.max(0, root.toRow) + step[0], Math.max(0, root.toColumn) + step[1], !!(e.modifiers & Qt.ShiftModifier));
        }
        e.accepted = true;
    }

    // Cell name and full contents.
    Rectangle {
        id: bar
        visible: !root.compact
        width: parent.width
        height: visible ? 52 : 0
        color: "transparent"
        Rectangle { anchors.fill: parent; anchors.bottomMargin: 8; radius: height / 2; color: theme.surfaceContainerHigh }
        Rectangle {
            id: nameChip
            x: 5
            y: 5
            width: Math.max(64, cellName.implicitWidth + 28)
            height: 34
            radius: root.fromRow < 0 ? 17 : 11
            color: root.fromRow < 0 ? theme.secondaryContainer : theme.primary
            Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Text {
                id: cellName
                anchors.centerIn: parent
                text: root.fromRow < 0 ? "–" : root.letters(root.leftColumn) + (root.topRow + 1)
                    + (root.topRow !== root.bottomRow || root.leftColumn !== root.rightColumn ? ":" + root.letters(root.rightColumn) + (root.bottomRow + 1) : "")
                color: root.fromRow < 0 ? theme.secondaryContainerFg : theme.primaryFg
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                font.weight: Font.DemiBold
            }
        }
        Text {
            anchors.left: nameChip.right
            anchors.right: parent.right
            anchors.margins: 14
            anchors.verticalCenter: nameChip.verticalCenter
            text: root.here ? (root.here.f || root.here.t).replace(/\n/g, " ") : (root.fromRow < 0 ? qsTr("Click a cell to see what is in it") : "")
            color: root.here ? theme.textMain : theme.textMuted
            elide: Text.ElideRight
            font.family: root.here && root.here.f ? theme.monoFont : theme.fontFamily
            font.pixelSize: theme.fs(13)
        }
    }

    // Column letters.
    Item {
        id: head
        x: root.gutter
        anchors.top: bar.bottom
        width: parent.width - x
        height: root.headHeight
        clip: true
        Repeater {
            model: root.lastColumn - root.firstColumn + 1
            delegate: Item {
                id: letter
                required property int index
                readonly property int c: root.firstColumn + index
                readonly property bool on: root.fromRow >= 0 && c >= root.leftColumn && c <= root.rightColumn
                x: root.edges[c] - grid.contentX
                width: root.edges[c + 1] - root.edges[c]
                height: head.height
                Rectangle {
                    anchors.fill: parent
                    anchors.rightMargin: root.gap
                    anchors.bottomMargin: root.gap + 1
                    radius: letter.on ? root.corner : height / 2
                    color: letter.on ? theme.primary : (letter.c < root.sheet.columns ? theme.secondaryContainer : theme.surfaceContainer)
                    Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                }
                Text {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: -root.gap / 2
                    anchors.verticalCenterOffset: -root.gap / 2
                    text: root.letters(letter.c)
                    color: letter.on ? theme.primaryFg : (letter.c < root.sheet.columns ? theme.secondaryContainerFg : theme.textMuted)
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11) * root.zoom
                    font.weight: letter.on ? Font.Bold : Font.Medium
                }
            }
        }
    }

    // Row numbers.
    Item {
        id: side
        anchors.top: head.bottom
        anchors.bottom: tabs.top
        width: root.gutter
        clip: true
        readonly property int first: Math.max(0, Math.floor(grid.contentY / root.rowHeight))
        Repeater {
            model: Math.ceil(side.height / root.rowHeight) + 1
            delegate: Item {
                id: number
                required property int index
                readonly property int r: side.first + index
                readonly property bool on: root.fromRow >= 0 && r >= root.topRow && r <= root.bottomRow
                visible: r < root.rowCount
                y: r * root.rowHeight - grid.contentY
                width: side.width
                height: root.rowHeight
                Rectangle {
                    anchors.fill: parent
                    anchors.rightMargin: root.gap + 1
                    anchors.bottomMargin: root.gap
                    radius: number.on ? root.corner : height / 2
                    color: number.on ? theme.primary : (number.r < root.sheet.rows.length ? theme.secondaryContainer : theme.surfaceContainer)
                    Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                }
                Text {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: -root.gap / 2
                    anchors.verticalCenterOffset: -root.gap / 2
                    text: number.r + 1
                    color: number.on ? theme.primaryFg : (number.r < root.sheet.rows.length ? theme.secondaryContainerFg : theme.textMuted)
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11) * root.zoom
                    font.weight: number.on ? Font.Bold : Font.Normal
                }
            }
        }
    }

    ListView {
        id: grid
        anchors.left: side.right
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.bottom: tabs.top
        clip: true
        // The mouse selects; the wheel and the bars scroll.
        interactive: false
        boundsBehavior: Flickable.StopAtBounds
        contentWidth: root.edges[root.columnCount]
        model: root.rowCount
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; interactive: true }
        ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded; interactive: true }
        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.ShiftModifier
            onWheel: function(e) {
                var d = e.angleDelta.x || e.angleDelta.y;
                grid.contentX = Math.max(0, Math.min(grid.contentWidth - grid.width, grid.contentX - d));
            }
        }

        delegate: Item {
            id: row
            required property int index
            readonly property var cells: root.sheet.rows[index] || []
            width: grid.contentWidth
            height: root.rowHeight
            // A tile for every cell of the table, also the empty ones.
            Repeater {
                model: row.index < root.sheet.rows.length ? Math.max(0, Math.min(root.lastColumn, root.sheet.columns - 1) - root.firstColumn + 1) : 0
                delegate: Rectangle {
                    required property int index
                    readonly property int c: root.firstColumn + index
                    x: root.edges[c]
                    width: root.edges[c + 1] - x - root.gap
                    height: row.height - root.gap
                    radius: root.corner
                    color: theme.surfaceContainer
                }
            }
            Repeater {
                model: {
                    var from = root.firstColumn, to = root.lastColumn, cells = row.cells, out = [];
                    for (var i = 0; i < cells.length; ++i) {
                        var c = cells[i], next = cells[i + 1], last = c.c + (c.w || 1);
                        // Plain text runs on over empty cells, as in Excel.
                        var end = !c.a && !c.g && last === c.c + 1 ? (next ? next.c : root.columnCount) : last;
                        if (c.c <= to && end > from) out.push({ cell: c, last: Math.min(last, root.columnCount), end: Math.min(end, root.columnCount) });
                    }
                    return out;
                }
                delegate: Rectangle {
                    id: cell
                    required property var modelData
                    readonly property var d: modelData.cell
                    x: root.edges[d.c]
                    width: root.edges[modelData.last] - x - root.gap
                    height: row.height - root.gap
                    radius: root.corner
                    color: d.g ? root.fillColor(d.g) : (d.w > 1 ? theme.surfaceContainerHigh : "transparent")
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        x: 11 * root.zoom
                        width: root.edges[cell.modelData.end] - cell.x - root.gap - 22 * root.zoom
                        horizontalAlignment: cell.d.a === "right" ? Text.AlignRight : (cell.d.a === "center" ? Text.AlignHCenter : Text.AlignLeft)
                        text: cell.d.t.indexOf("\n") >= 0 ? cell.d.t.replace(/\n/g, " ") : cell.d.t
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: {
                            if (cell.d.g && theme.isDark) return theme.textMain;
                            if (cell.d.g) return cell.d.k || (Qt.color(cell.d.g).hslLightness > 0.55 ? "#1b1b1b" : "white");
                            if (!cell.d.k) return theme.textMain;
                            // Colors are picked for white paper.
                            var c = Qt.color(cell.d.k);
                            return theme.isDark && c.hslLightness < 0.6 ? Qt.hsla(Math.max(0, c.hslHue), c.hslSaturation, 0.72, 1) : c;
                        }
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(13) * root.zoom
                        font.bold: !!cell.d.b
                        font.italic: !!cell.d.i
                    }
                }
            }
        }

        // Glides from cell to cell; scrolling moves it along at once.
        Rectangle {
            parent: grid.contentItem
            z: 5
            visible: root.fromRow >= 0
            x: root.edges[Math.max(0, root.leftColumn)] - 1
            y: Math.max(0, root.topRow) * root.rowHeight - 1
            width: root.edges[Math.max(0, root.rightColumn) + 1] - root.edges[Math.max(0, root.leftColumn)] - root.gap + 2
            height: (root.bottomRow - root.topRow + 1) * root.rowHeight - root.gap + 2
            Behavior on x { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            Behavior on y { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            Behavior on height { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            radius: root.corner + 1
            color: root.topRow === root.bottomRow && root.leftColumn === root.rightColumn ? "transparent" : Qt.rgba(theme.primary.r, theme.primary.g, theme.primary.b, 0.16)
            border.width: 2
            border.color: theme.primary
        }
        MouseArea {
            parent: grid
            anchors.fill: parent
            anchors.rightMargin: 12
            anchors.bottomMargin: 12
            z: -1
            preventStealing: true
            function pick(m, extend) {
                root.select(Math.floor((m.y + grid.contentY) / root.rowHeight), root.columnAt(m.x + grid.contentX), extend);
            }
            onPressed: function(m) { root.forceActiveFocus(); pick(m, !!(m.modifiers & Qt.ShiftModifier) && root.fromRow >= 0); }
            onPositionChanged: function(m) { pick(m, true); }
        }
    }

    // Sheet names.
    Rectangle {
        id: tabs
        anchors.bottom: parent.bottom
        width: parent.width
        visible: root.sheets.length > 1
        height: visible ? 48 : 0
        color: "transparent"
        ListView {
            id: names
            anchors.fill: parent
            anchors.topMargin: 8
            orientation: ListView.Horizontal
            spacing: 6
            clip: true
            model: root.sheets.length
            delegate: Rectangle {
                id: pill
                required property int index
                readonly property bool on: root.sheetIndex === index
                width: Math.min(240, sheetName.implicitWidth + 40)
                height: names.height
                radius: on ? 10 : height / 2
                color: on ? theme.primary : (pillMouse.containsMouse ? theme.hoverOn(theme.secondaryContainer, theme.secondaryContainerFg) : theme.secondaryContainer)
                Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Accessible.role: Accessible.PageTab
                Accessible.name: sheetName.text
                Text {
                    id: sheetName
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, 192)
                    elide: Text.ElideRight
                    text: root.sheets[pill.index].name
                    color: pill.on ? theme.primaryFg : theme.secondaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                    font.weight: pill.on ? Font.DemiBold : Font.Medium
                }
                MouseArea { id: pillMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.sheetIndex = pill.index }
            }
        }
    }
}
