import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// PathCompletions -- what the path being typed could become, listed under the
// path bar. It never takes focus: the path field keeps it and calls move().
LoafPopup {
    id: root

    // The path bar, which the list opens under.
    required property Item bar
    property var items: []
    // Row picked with the arrow keys; -1 leaves the typed text in charge.
    property int current: -1
    readonly property var currentItem: current >= 0 && current < items.length ? items[current] : null

    signal picked(var item)

    // openAt works in window coordinates.
    parent: Overlay.overlay
    width: Math.max(bar.width, 280)
    focus: false
    closePolicy: Popup.NoAutoClose
    contentPadding: 6
    transformOrigin: Item.Top

    function show(list) {
        items = list;
        current = -1;
        if (list.length > 0) {
            var p = bar.mapToItem(null, 0, bar.height + 6);
            openAt(p.x, p.y);
        } else {
            close();
        }
    }

    function move(step) {
        if (items.length === 0)
            return;
        // One stop past either end goes back to the typed text.
        var next = current + step;
        current = next < -1 ? items.length - 1 : (next >= items.length ? -1 : next);
        if (current >= 0)
            list.positionViewAtIndex(current, ListView.Contain);
    }

    ListView {
        id: list
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(contentHeight, 8 * 34)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.items

        delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            readonly property bool isCurrent: root.current === index
            width: ListView.view.width
            height: 34
            radius: theme.scaledRadius(10)
            color: isCurrent ? theme.secondaryContainer
                : (rowMouse.containsMouse ? theme.hoverOverlay : "transparent")
            Accessible.role: Accessible.ListItem
            Accessible.name: modelData.name

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 8
                LoafIcon {
                    name: row.modelData.is_dir ? "folder" : "file"
                    size: 15
                    color: row.isCurrent ? theme.secondaryContainerFg : theme.textMuted
                }
                Text {
                    Layout.fillWidth: true
                    text: row.modelData.name
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                    color: row.isCurrent ? theme.secondaryContainerFg : theme.textMain
                    font.pixelSize: theme.fs(13)
                }
            }
            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.picked(row.modelData)
            }
        }
    }
}
