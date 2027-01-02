import QtQuick
import QtQuick.Layouts
import app.loaf

// Rows that can be dragged into a new order and shown or hidden. Shared by the
// right-click menu, sidebar and top bar settings so they all work the same way.
//
// rows: [{ key, label, icon, group,      rows move only within their group
//          shown, hideable, movable,     all default to true
//          depth,                        1 indents a submenu entry
//          expandable, expanded,         the row has a submenu to open
//          detail,                       small muted line under the label
//          shortcut,                     small muted text on the right
//          tip,                          hover text
//          actions: [{ icon, label, run: function() {} }] },
//        { header: true, label },
//        { footer: true, group, actions }]  full-size "add" buttons
//
// The list only reports what was asked for; the owner stores it and passes the
// new rows back in. Delegates are kept by key so that changes can animate.
Item {
    id: list

    property var rows: []
    readonly property int rowHeight: 48
    readonly property int spacing: 2
    readonly property int moveDuration: theme.animate ? 220 : 0

    // beforeKey is "" to move to the end of the group.
    signal moved(string key, string beforeKey, string group)
    signal toggled(string key, bool shown, string group)
    signal expandToggled(string key)

    property real contentHeight: 0
    // Not animated here: SettingCard already eases its body to the new height.
    implicitHeight: contentHeight
    implicitWidth: 200
    Layout.fillWidth: true
    Layout.preferredHeight: contentHeight

    property bool completed: false
    // Off until the first layout, so opening the page does not animate.
    property bool ready: false
    // The model id of each entry of rows.
    property var uids: []

    property int dragFrom: -1
    property int dropAt: -1
    property real grabOffset: 0
    property point dragPoint: Qt.point(0, 0)

    onRowsChanged: sync()
    Component.onCompleted: {
        completed = true;
        sync();
        Qt.callLater(function() { list.ready = true; });
    }

    ListModel { id: entries }

    function isRow(i) {
        return !rows[i].header && !rows[i].footer;
    }

    function sync() {
        if (!completed)
            return;
        // The row indexes of a running drag no longer hold.
        release();
        var ids = [];
        var data = {};
        (rows || []).forEach(function(row) {
            var uid = row.header ? "h:" + row.label
                : row.footer ? "f:" + row.group : "r:" + (row.group || "") + "/" + row.key;
            while (data[uid] !== undefined)
                uid += "+";
            data[uid] = row;
            ids.push(uid);
        });
        uids = ids;

        var at = 0;
        ids.forEach(function(uid) {
            while (at < entries.count && data[entries.get(at).uid] === undefined)
                ++at;
            if (at >= entries.count || entries.get(at).uid !== uid) {
                var found = -1;
                for (var j = at + 1; j < entries.count && found < 0; ++j)
                    if (entries.get(j).uid === uid)
                        found = j;
                if (found >= 0)
                    entries.move(found, at, 1);
                else
                    entries.insert(at, { uid: uid });
            }
            ++at;
        });

        for (var i = 0; i < repeater.count; ++i) {
            var item = repeater.itemAt(i);
            if (!item)
                continue;
            var row = data[item.uid];
            item.leaving = row === undefined;
            if (row !== undefined)
                item.row = row;
        }
        relayout();
    }

    function liveItems() {
        var out = {};
        for (var i = 0; i < repeater.count; ++i) {
            var item = repeater.itemAt(i);
            if (item && !item.leaving)
                out[item.uid] = item;
        }
        return out;
    }

    // Row indexes as laid out: the dragged block sits where it would be dropped.
    function arrangement(withBlock) {
        var order = [];
        var block = [];
        var end = dragFrom >= 0 ? blockEnd(dragFrom) : -1;
        for (var i = 0; i < rows.length; ++i)
            (i >= dragFrom && i < end ? block : order).push(i);
        if (withBlock && block.length > 0) {
            var at = order.indexOf(dropAt);
            Array.prototype.splice.apply(order, [at < 0 ? order.length : at, 0].concat(block));
        }
        return order;
    }

    function relayout() {
        var items = liveItems();
        var y = 0;
        arrangement(true).forEach(function(i) {
            var item = items[uids[i]];
            if (!item)
                return;
            if (!item.placed) {
                // In place before the animations turn on; only the height grows.
                item.y = y;
                item.placed = true;
                item.grown = true;
            } else if (!item.dragged) {
                item.y = y;
            }
            y += item.slotHeight + spacing;
        });
        contentHeight = Math.max(0, y - spacing);
    }

    // Index just past a row and the deeper rows under it.
    function blockEnd(i) {
        var j = i + 1;
        while (j < rows.length && isRow(j) && (rows[j].depth || 0) > (rows[i].depth || 0))
            ++j;
        return j;
    }

    function siblings(i) {
        var row = rows[i];
        var out = [];
        for (var j = 0; j < rows.length; ++j)
            if (isRow(j) && rows[j].group === row.group && (rows[j].depth || 0) === (row.depth || 0))
                out.push(j);
        return out;
    }

    // First index after the group of the row at i, where "move to the end" lands.
    function groupEnd(i) {
        var group = siblings(i);
        return blockEnd(group[group.length - 1]);
    }

    function step(i, direction) {
        var group = siblings(i);
        var next = group.indexOf(i) + direction;
        if (next < 0 || next >= group.length)
            return;
        var before = direction < 0 ? rows[group[next]].key
            : (next + 1 < group.length ? rows[group[next + 1]].key : "");
        moved(rows[i].key, before, rows[i].group || "");
    }

    function startDrag(i, scenePoint) {
        var items = liveItems();
        var item = items[uids[i]];
        if (!item)
            return;
        dragPoint = scenePoint;
        grabOffset = list.mapFromItem(null, scenePoint.x, scenePoint.y).y - item.y;
        dragFrom = i;
        var group = siblings(i);
        var own = group.indexOf(i);
        dropAt = own + 1 < group.length ? group[own + 1] : groupEnd(i);
        for (var j = i; j < blockEnd(i); ++j)
            if (items[uids[j]])
                items[uids[j]].dragged = true;
    }

    function updateDrag() {
        if (dragFrom < 0)
            return;
        var items = liveItems();
        var top = list.mapFromItem(null, dragPoint.x, dragPoint.y).y - grabOffset;
        top = Math.max(-rowHeight / 2, Math.min(contentHeight - rowHeight / 2, top));
        var offset = 0;
        for (var j = dragFrom; j < blockEnd(dragFrom); ++j) {
            var item = items[uids[j]];
            if (!item)
                continue;
            item.y = top + offset;
            offset += item.slotHeight + spacing;
        }

        // Where each gap would put the block, measured without the block.
        var tops = {};
        var y = 0;
        arrangement(false).forEach(function(i) {
            tops[i] = y;
            if (items[uids[i]])
                y += items[uids[i]].slotHeight + spacing;
        });
        var end = groupEnd(dragFrom);
        var best = end;
        var distance = Math.abs(top - (tops[end] === undefined ? y : tops[end]));
        siblings(dragFrom).forEach(function(i) {
            if (i !== dragFrom && Math.abs(top - tops[i]) < distance) {
                best = i;
                distance = Math.abs(top - tops[i]);
            }
        });
        if (best !== dropAt) {
            dropAt = best;
            relayout();
        }
    }

    function release() {
        for (var i = 0; i < repeater.count; ++i)
            if (repeater.itemAt(i))
                repeater.itemAt(i).dragged = false;
        dragFrom = -1;
        dropAt = -1;
    }

    function cancelDrag() {
        if (dragFrom < 0)
            return;
        release();
        relayout();
    }

    function drop() {
        if (dragFrom < 0)
            return;
        var row = rows[dragFrom];
        var group = siblings(dragFrom);
        var own = group.indexOf(dragFrom);
        var before = dropAt < groupEnd(dragFrom) ? rows[dropAt].key : "";
        var unchanged = (own + 1 < group.length && group[own + 1] === dropAt)
            || (own === group.length - 1 && before === "");
        release();
        if (!unchanged)
            moved(row.key, before, row.group || "");
        relayout();
    }

    // A long list scrolls the page under it while a row is dragged to an edge.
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
            list.updateDrag();
        }
    }

    Repeater {
        id: repeater
        model: entries
        // Rows can arrive after the first sync, so lay them out when they do.
        onItemAdded: Qt.callLater(list.sync)

        delegate: Item {
            id: delegate
            required property string uid
            required property int index

            property var row: ({})
            property bool placed: false
            property bool grown: false
            property bool leaving: false
            property bool dragged: false

            readonly property bool header: row.header === true
            readonly property bool footer: row.footer === true
            readonly property bool entry: !header && !footer
            readonly property bool shown: row.shown !== false
            readonly property bool movable: row.movable !== false
            readonly property int slotHeight: footer ? 58 : (header ? 42 : list.rowHeight)
            readonly property int rowIndex: list.uids.indexOf(uid)
            readonly property bool animated: list.ready && placed && theme.animate

            width: list.width
            height: grown && !leaving ? slotHeight : 0
            opacity: grown && !leaving ? 1 : 0
            z: dragged ? 2 : (leaving ? -1 : 0)
            enabled: !leaving
            clip: height < slotHeight

            Behavior on y { enabled: delegate.animated && !delegate.dragged; NumberAnimation { duration: list.moveDuration; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            Behavior on height { enabled: delegate.animated; NumberAnimation { duration: list.moveDuration; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            Behavior on opacity { enabled: delegate.animated; NumberAnimation { duration: list.moveDuration; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

            Timer {
                interval: list.moveDuration + 20
                running: delegate.leaving
                onTriggered: entries.remove(delegate.index)
            }

            Text {
                visible: delegate.header
                x: 8
                y: delegate.slotHeight - height - 6
                text: delegate.header ? delegate.row.label : ""
                color: theme.primary
                font.pixelSize: theme.fs(12)
                font.bold: true
                font.family: theme.fontFamily
            }

            RowLayout {
                visible: delegate.footer
                x: 8
                y: 10
                spacing: 8
                Repeater {
                    model: delegate.footer ? (delegate.row.actions || []) : []
                    delegate: LoafButton {
                        required property var modelData
                        icon: modelData.icon
                        text: modelData.label
                        variant: "tonal"
                        onClicked: modelData.run()
                    }
                }
            }

            Item {
                visible: delegate.entry
                x: (delegate.row.depth || 0) * 32
                width: parent.width - x
                height: delegate.slotHeight
                scale: delegate.dragged ? 1.02 : 1
                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                Rectangle {
                    anchors.fill: parent
                    anchors.topMargin: 4
                    anchors.bottomMargin: -4
                    radius: theme.radiusM
                    color: theme.shadow
                    opacity: delegate.dragged ? 1 : 0
                    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: theme.radiusM
                    // Opaque while lifted, so the rows passing under stay hidden.
                    color: delegate.dragged ? theme.surfaceContainerHighest
                        : Qt.rgba(theme.hoverOverlay.r, theme.hoverOverlay.g, theme.hoverOverlay.b,
                                  rowHover.hovered ? theme.hoverOverlay.a : 0)
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                }

                HoverHandler {
                    id: rowHover
                    onHoveredChanged: {
                        if (typeof tooltip === "undefined" || !delegate.row.tip)
                            return;
                        if (hovered)
                            tooltip.show(delegate, delegate.row.tip);
                        else
                            tooltip.hide(delegate);
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 12

                    Item {
                        Layout.preferredWidth: 24
                        Layout.fillHeight: true
                        opacity: delegate.movable ? 1 : 0

                        activeFocusOnTab: delegate.movable
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Move %1 with the arrow keys").arg(delegate.row.label || "")
                        Keys.onUpPressed: list.step(delegate.rowIndex, -1)
                        Keys.onDownPressed: list.step(delegate.rowIndex, 1)

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "dots-six-vertical"
                            size: 18
                            color: grip.containsMouse || delegate.dragged || parent.activeFocus ? theme.primary : theme.outline
                        }

                        MouseArea {
                            id: grip
                            anchors.fill: parent
                            enabled: delegate.movable
                            hoverEnabled: true
                            preventStealing: true
                            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                            onPressed: function(mouse) {
                                list.startDrag(delegate.rowIndex, mapToItem(null, mouse.x, mouse.y));
                            }
                            onPositionChanged: function(mouse) {
                                if (!pressed)
                                    return;
                                list.dragPoint = mapToItem(null, mouse.x, mouse.y);
                                list.updateDrag();
                            }
                            onReleased: list.drop()
                            onCanceled: list.cancelDrag()
                        }
                    }

                    LoafIcon {
                        name: delegate.row.icon || "dot"
                        size: 18
                        color: delegate.shown ? theme.textMain : theme.outline
                        opacity: delegate.shown ? 1 : 0.6
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        spacing: 2
                        opacity: delegate.shown ? 1 : 0.5
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                        Text {
                            Layout.fillWidth: true
                            text: delegate.row.label || ""
                            color: theme.textMain
                            font.pixelSize: theme.fs(13)
                            font.weight: theme.fontWeight
                            font.family: theme.fontFamily
                            elide: Text.ElideRight
                        }

                        Text {
                            visible: text.length > 0
                            Layout.fillWidth: true
                            text: delegate.row.detail || ""
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            font.weight: theme.fontWeight
                            font.family: theme.fontFamily
                            elide: Text.ElideRight
                        }
                    }

                    Text {
                        visible: text.length > 0 && list.width >= 380
                        text: delegate.row.shortcut || ""
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        font.family: theme.fontFamily
                    }

                    RowLayout {
                        spacing: 2
                        Repeater {
                            model: delegate.entry ? (delegate.row.actions || []) : []
                            delegate: LoafButton {
                                required property var modelData
                                icon: modelData.icon
                                variant: "text"
                                accessibleName: modelData.label
                                onClicked: modelData.run()
                            }
                        }
                    }

                    LoafButton {
                        visible: delegate.row.expandable === true
                        icon: "caret-right"
                        variant: "text"
                        rotation: delegate.row.expanded ? 90 : 0
                        Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: list.moveDuration; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                        accessibleName: delegate.row.expanded ? qsTr("Close the %1 submenu").arg(delegate.row.label || "")
                                                              : qsTr("Open the %1 submenu").arg(delegate.row.label || "")
                        onClicked: list.expandToggled(delegate.row.key)
                    }

                    LoafSwitch {
                        id: shownSwitch
                        readonly property bool usable: delegate.entry && delegate.row.hideable !== false
                        Layout.preferredWidth: 46
                        opacity: usable ? 1 : 0
                        enabled: usable
                        activeFocusOnTab: usable
                        Accessible.name: qsTr("Show %1").arg(delegate.row.label || "")
                        Keys.onSpacePressed: toggle()
                        Keys.onReturnPressed: toggle()
                        onToggled: function(on) { list.toggled(delegate.row.key, on, delegate.row.group || ""); }

                        Rectangle {
                            anchors.fill: parent
                            radius: theme.pillRadius(width, height)
                            color: "transparent"
                            border.width: 2
                            border.color: theme.primary
                            visible: nativeBridge.keyboardNav && shownSwitch.activeFocus
                        }
                    }

                    // The switch writes its own state, which would end a plain binding.
                    Binding {
                        target: shownSwitch
                        property: "checked"
                        value: delegate.shown
                    }
                }
            }
        }
    }
}
