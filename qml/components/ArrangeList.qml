import QtQuick
import QtQuick.Layouts
import app.loaf

// Rows that can be dragged into a new order and shown or hidden. Shared by the
// right-click menu, sidebar and top bar settings so they all work the same way.
//
// rows: [{ key, label, icon, group,      rows move only within their group
//          shown, hideable, movable,     both default to true
//          depth,                        1 indents a submenu entry
//          detail,                       small muted text on the right
//          actions: [{ icon, label, run: function() {} }] },
//        { header: true, label, actions }]  header actions show their label
//
// The list only reports what was asked for; the owner stores it and passes the
// new rows back in.
ColumnLayout {
    id: list

    property var rows: []
    readonly property int rowHeight: 40

    // beforeKey is "" to move to the end of the group.
    signal moved(string key, string beforeKey, string group)
    signal toggled(string key, bool shown, string group)

    property int dragFrom: -1
    property int dropAt: -1
    // Row moved with the arrow keys, so its grip keeps focus after a rebuild.
    property string focusKey: ""

    spacing: 2
    Layout.fillWidth: true

    // First and last row index of the group the row at i belongs to. A row and
    // the deeper rows under it travel together.
    function siblings(i) {
        var row = rows[i];
        var out = [];
        for (var j = 0; j < rows.length; ++j)
            if (!rows[j].header && rows[j].group === row.group && (rows[j].depth || 0) === (row.depth || 0))
                out.push(j);
        return out;
    }

    function step(i, direction) {
        var group = siblings(i);
        var at = group.indexOf(i);
        var next = at + direction;
        if (next < 0 || next >= group.length)
            return;
        focusKey = (rows[i].group || "") + "/" + rows[i].key;
        var before = direction < 0 ? rows[group[next]].key
            : (next + 1 < group.length ? rows[group[next + 1]].key : "");
        moved(rows[i].key, before, rows[i].group || "");
    }

    // Index just past a group: after its last row and that row's deeper rows.
    function endOf(from) {
        var group = siblings(from);
        var i = group[group.length - 1] + 1;
        while (i < rows.length && !rows[i].header && (rows[i].depth || 0) > (rows[from].depth || 0))
            ++i;
        return i;
    }

    // Nearest sibling boundary to a height in the list: the row index to drop
    // in front of, or endOf(from) for the end of the group.
    function boundaryFor(from, y) {
        var group = siblings(from);
        for (var n = 0; n < group.length; ++n) {
            var item = repeater.itemAt(group[n]);
            if (item && y < item.y + item.height / 2)
                return group[n];
        }
        return endOf(from);
    }

    // First row after the group of the row at i, where "move to the end" lands.
    function groupEnd(i) {
        if (i < 0 || i >= rows.length)
            return rows.length;
        var group = siblings(i);
        var j = group[group.length - 1] + 1;
        while (j < rows.length && !rows[j].header && (rows[j].depth || 0) > (rows[i].depth || 0))
            ++j;
        return j;
    }

    function drop() {
        if (dragFrom >= 0 && dropAt >= 0 && dropAt !== dragFrom) {
            var row = rows[dragFrom];
            var group = siblings(dragFrom);
            var at = group.indexOf(dragFrom);
            var before = dropAt < endOf(dragFrom) ? rows[dropAt].key : "";
            var unchanged = (at + 1 < group.length && group[at + 1] === dropAt)
                || (at === group.length - 1 && before === "");
            if (!unchanged)
                moved(row.key, before, row.group || "");
        }
        dragFrom = -1;
        dropAt = -1;
    }

    // A long list scrolls the page under it while a row is dragged to an edge.
    property point dragPoint: Qt.point(0, 0)
    Timer {
        interval: 16
        repeat: true
        running: list.dragFrom >= 0
        onTriggered: {
            var view = list.parent;
            while (view && view.contentY === undefined)
                view = view.parent;
            if (!view)
                return;
            var y = view.mapFromItem(null, list.dragPoint.x, list.dragPoint.y).y;
            var edge = 48;
            var by = y < edge ? y - edge : (y > view.height - edge ? y - view.height + edge : 0);
            var next = Math.max(view.originY, Math.min(view.originY + view.contentHeight - view.height,
                view.contentY + Math.max(-edge, Math.min(edge, by)) / 3));
            if (by === 0 || next === view.contentY)
                return;
            view.contentY = next;
            list.dropAt = list.boundaryFor(list.dragFrom, list.mapFromItem(null, list.dragPoint.x, list.dragPoint.y).y);
        }
    }

    Repeater {
        id: repeater
        model: list.rows

        delegate: Item {
            id: delegate
            required property var modelData
            required property int index
            readonly property bool header: modelData.header === true
            readonly property bool shown: modelData.shown !== false
            readonly property bool movable: modelData.movable !== false
            readonly property bool headerButtons: header && !!modelData.actions
            Layout.fillWidth: true
            Layout.preferredHeight: headerButtons ? 42 : (header ? 30 : list.rowHeight)

            Text {
                id: headerText
                visible: delegate.header
                anchors.left: parent.left
                anchors.leftMargin: 8
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 4
                text: delegate.header ? delegate.modelData.label : ""
                color: theme.primary
                font.pixelSize: theme.fs(11)
                font.bold: true
                font.family: theme.fontFamily
            }

            RowLayout {
                visible: delegate.header
                anchors.right: parent.right
                anchors.rightMargin: 4
                anchors.verticalCenter: headerText.verticalCenter
                Repeater {
                    model: delegate.header ? (delegate.modelData.actions || []) : []
                    delegate: LoafButton {
                        required property var modelData
                        icon: modelData.icon
                        text: modelData.label
                        variant: "text"
                        onClicked: modelData.run()
                    }
                }
            }

            // Where a dragged row would land.
            Rectangle {
                visible: list.dragFrom >= 0 && (list.dropAt === delegate.index
                    || (list.dropAt === list.rows.length && list.groupEnd(list.dragFrom) === delegate.index))
                width: parent.width
                height: 2
                radius: 1
                y: -2
                color: theme.primary
            }

            Rectangle {
                visible: !delegate.header
                anchors.fill: parent
                anchors.leftMargin: (delegate.modelData.depth || 0) * 28
                radius: theme.radiusM
                color: list.dragFrom === delegate.index ? theme.secondaryContainer
                    : (rowHover.hovered ? theme.hoverOverlay : "transparent")

                HoverHandler { id: rowHover }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 6
                    anchors.rightMargin: 4
                    spacing: 10

                    Item {
                        Layout.preferredWidth: 20
                        Layout.fillHeight: true
                        opacity: delegate.movable ? 1 : 0

                        activeFocusOnTab: delegate.movable
                        Component.onCompleted: {
                            if (list.focusKey === (delegate.modelData.group || "") + "/" + delegate.modelData.key) {
                                list.focusKey = "";
                                forceActiveFocus();
                            }
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Move %1 with the arrow keys").arg(delegate.modelData.label || "")
                        Keys.onUpPressed: list.step(delegate.index, -1)
                        Keys.onDownPressed: list.step(delegate.index, 1)

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "dots-six-vertical"
                            size: 16
                            color: grip.containsMouse || parent.activeFocus ? theme.primary : theme.outline
                        }

                        MouseArea {
                            id: grip
                            anchors.fill: parent
                            enabled: delegate.movable
                            hoverEnabled: true
                            preventStealing: true
                            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                            onPressed: function(mouse) {
                                list.dragPoint = mapToItem(null, mouse.x, mouse.y);
                                list.dragFrom = delegate.index;
                                list.dropAt = delegate.index;
                            }
                            onPositionChanged: function(mouse) {
                                if (!pressed)
                                    return;
                                list.dragPoint = mapToItem(null, mouse.x, mouse.y);
                                list.dropAt = list.boundaryFor(delegate.index, mapToItem(list, mouse.x, mouse.y).y);
                            }
                            onReleased: list.drop()
                            onCanceled: { list.dragFrom = -1; list.dropAt = -1; }
                        }
                    }

                    LoafIcon {
                        name: delegate.modelData.icon || "dot"
                        size: 16
                        color: delegate.shown ? theme.textMain : theme.outline
                    }

                    Text {
                        Layout.fillWidth: true
                        text: delegate.modelData.label || ""
                        color: delegate.shown ? theme.textMain : theme.textMuted
                        opacity: delegate.shown ? 1 : 0.6
                        font.pixelSize: theme.fs(13)
                        font.family: theme.fontFamily
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: text.length > 0
                        Layout.maximumWidth: list.width * 0.4
                        elide: Text.ElideMiddle
                        text: delegate.modelData.detail || ""
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        font.family: theme.fontFamily
                    }

                    Repeater {
                        model: delegate.modelData.actions || []
                        delegate: LoafButton {
                            required property var modelData
                            icon: modelData.icon
                            variant: "text"
                            Accessible.name: modelData.label
                            tooltipText: modelData.label
                            onClicked: modelData.run()
                        }
                    }

                    LoafButton {
                        visible: delegate.modelData.hideable !== false
                        icon: delegate.shown ? "eye" : "eye-slash"
                        variant: "text"
                        Accessible.name: delegate.shown ? qsTr("Hide %1").arg(delegate.modelData.label || "")
                                                        : qsTr("Show %1").arg(delegate.modelData.label || "")
                        onClicked: list.toggled(delegate.modelData.key, !delegate.shown, delegate.modelData.group || "")
                    }
                }
            }
        }
    }

    // Drop line for the end of the list.
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 2
        radius: 1
        color: list.dragFrom >= 0 && list.dropAt === list.rows.length
            && list.groupEnd(list.dragFrom) === list.rows.length ? theme.primary : "transparent"
    }
}
