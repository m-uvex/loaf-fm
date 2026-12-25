import QtQuick
import QtQuick.Controls
import app.loaf

// A workbook: a grid with fixed headers, one sheet at a time. Cells can be
// selected and copied. Only the cells on screen exist.
FocusScope {
    id: root

    property var sheets: []
    property real zoom: 1
    property bool compact: false
    property bool active: true
    property int sheetIndex: 0
    readonly property alias flick: grid
    readonly property var sheet: sheets[sheetIndex] || { rows: [], widths: [], columns: 0 }

    readonly property real rowHeight: Math.round(28 * zoom)
    readonly property real headHeight: Math.round(28 * zoom)
    readonly property real gutter: Math.round((14 + 9 * String(rowCount).length) * Math.max(0.8, zoom))
    // An empty margin around the data, so a small table still looks like a sheet.
    readonly property int rowCount: Math.max(sheet.rows.length + 2, 40)
    readonly property int columnCount: Math.max(sheet.columns + 1, 26)
    // Left edge of every column, and the end of the last.
    readonly property var edges: {
        var out = [0];
        for (var i = 0; i < columnCount; ++i) {
            var w = sheet.widths[i];
            out.push(out[i] + Math.round((w === undefined ? 80 : w) * zoom));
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
        height: visible ? 40 : 0
        color: theme.surfaceContainer
        Rectangle {
            id: nameChip
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(56, cellName.implicitWidth + 20)
            height: 26
            radius: 13
            color: theme.secondaryContainer
            Text {
                id: cellName
                anchors.centerIn: parent
                text: root.fromRow < 0 ? "–" : root.letters(root.leftColumn) + (root.topRow + 1)
                    + (root.topRow !== root.bottomRow || root.leftColumn !== root.rightColumn ? ":" + root.letters(root.rightColumn) + (root.bottomRow + 1) : "")
                color: theme.secondaryContainerFg
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                font.weight: Font.DemiBold
            }
        }
        Text {
            anchors.left: nameChip.right
            anchors.right: parent.right
            anchors.margins: 12
            anchors.verticalCenter: parent.verticalCenter
            text: root.here ? (root.here.f || root.here.t).replace(/\n/g, " ") : ""
            color: theme.textMain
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
            delegate: Rectangle {
                id: letter
                required property int index
                readonly property int c: root.firstColumn + index
                readonly property bool on: root.fromRow >= 0 && c >= root.leftColumn && c <= root.rightColumn
                x: root.edges[c] - grid.contentX
                width: root.edges[c + 1] - root.edges[c]
                height: head.height
                clip: true
                color: on ? theme.secondaryContainer : theme.surfaceContainer
                Text {
                    anchors.centerIn: parent
                    text: root.letters(letter.c)
                    color: letter.on ? theme.secondaryContainerFg : theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11) * root.zoom
                    font.weight: letter.on ? Font.Bold : Font.Medium
                }
                Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: theme.outlineVariant; opacity: 0.6 }
            }
        }
    }
    Rectangle { anchors.top: bar.bottom; width: root.gutter; height: root.headHeight; color: theme.surfaceContainer }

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
            delegate: Rectangle {
                id: number
                required property int index
                readonly property int r: side.first + index
                readonly property bool on: root.fromRow >= 0 && r >= root.topRow && r <= root.bottomRow
                visible: r < root.rowCount
                y: r * root.rowHeight - grid.contentY
                width: side.width
                height: root.rowHeight
                color: on ? theme.secondaryContainer : theme.surfaceContainer
                Text {
                    anchors.centerIn: parent
                    text: number.r + 1
                    color: number.on ? theme.secondaryContainerFg : theme.textMuted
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
            Rectangle { y: parent.height - 1; width: parent.width; height: 1; color: theme.outlineVariant; opacity: 0.35 }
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
                    width: root.edges[modelData.last] - x
                    height: row.height - 1
                    color: d.g || (d.w > 1 ? theme.surfaceContainerLow : "transparent")
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        x: 6 * root.zoom
                        width: root.edges[cell.modelData.end] - cell.x - 12 * root.zoom
                        horizontalAlignment: cell.d.a === "right" ? Text.AlignRight : (cell.d.a === "center" ? Text.AlignHCenter : Text.AlignLeft)
                        text: cell.d.t.indexOf("\n") >= 0 ? cell.d.t.replace(/\n/g, " ") : cell.d.t
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: {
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

        // Column lines, once for the whole view.
        Repeater {
            model: root.lastColumn - root.firstColumn + 1
            delegate: Rectangle {
                required property int index
                parent: grid
                x: root.edges[root.firstColumn + index + 1] - grid.contentX - 1
                width: 1
                height: grid.height
                color: theme.outlineVariant
                opacity: 0.35
            }
        }
        Rectangle {
            parent: grid
            visible: root.fromRow >= 0
            x: root.edges[Math.max(0, root.leftColumn)] - grid.contentX - 1
            y: root.topRow * root.rowHeight - grid.contentY - 1
            width: root.edges[Math.max(0, root.rightColumn) + 1] - root.edges[Math.max(0, root.leftColumn)] + 1
            height: (root.bottomRow - root.topRow + 1) * root.rowHeight + 1
            radius: 4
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
        height: visible ? 44 : 0
        color: theme.surfaceContainer
        ListView {
            id: names
            anchors.fill: parent
            anchors.margins: 6
            orientation: ListView.Horizontal
            spacing: 6
            clip: true
            model: root.sheets.length
            delegate: Rectangle {
                id: pill
                required property int index
                readonly property bool on: root.sheetIndex === index
                width: Math.min(220, sheetName.implicitWidth + 28)
                height: names.height
                radius: on ? 10 : height / 2
                color: on ? theme.primary : (pillMouse.containsMouse ? theme.hoverOverlay : theme.surfaceContainerHigh)
                Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                Accessible.role: Accessible.PageTab
                Accessible.name: sheetName.text
                Text {
                    id: sheetName
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, 192)
                    elide: Text.ElideRight
                    text: root.sheets[pill.index].name
                    color: pill.on ? theme.primaryFg : theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                    font.weight: pill.on ? Font.DemiBold : Font.Medium
                }
                MouseArea { id: pillMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.sheetIndex = pill.index }
            }
        }
    }
}
