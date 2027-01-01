import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

Rectangle {
    id: tree

    property alias folders: folders

    implicitHeight: 300
    color: theme.surfaceContainerLow
    radius: theme.radiusL
    border.color: theme.outlineAlpha(theme.borderSubtle)
    border.width: 1

    ListView {
        id: list

        anchors.fill: parent
        anchors.margins: 7
        clip: true
        activeFocusOnTab: true
        boundsBehavior: Flickable.StopAtBounds
        highlightMoveDuration: 0
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Keys.onLeftPressed: folders.navigate(currentIndex, false)
        Keys.onRightPressed: folders.navigate(currentIndex, true)
        Keys.onReturnPressed: folders.select(currentIndex)
        Keys.onEnterPressed: folders.select(currentIndex)
        Keys.onSpacePressed: folders.select(currentIndex)

        model: DirectoryTreeModel {
            id: folders

            onPosition_requested: function (row) {
                list.currentIndex = row;
                list.positionViewAtIndex(row, ListView.Contain);
            }
        }

        delegate: Rectangle {
            id: entry

            required property int index
            required property int depth
            required property string folderName
            required property string folderPath
            required property string folderIcon
            required property bool expanded
            required property bool expandable
            required property bool selected
            required property bool loading
            required property bool failed

            width: list.width - 6
            height: Math.max(34, theme.fs(13) + 18)
            radius: theme.radiusM
            color: selected ? theme.primaryContainer
                : (mouse.containsMouse || arrow.containsMouse) ? theme.surfaceContainerHighest : "transparent"
            border.color: list.activeFocus && ListView.isCurrentItem ? theme.primary : "transparent"
            border.width: list.activeFocus && ListView.isCurrentItem ? 1.5 : 0
            Accessible.role: Accessible.TreeItem
            Accessible.name: folderPath
            Accessible.selected: selected
            Accessible.onPressAction: folders.select(index)

            MouseArea {
                id: mouse

                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    list.forceActiveFocus();
                    list.currentIndex = entry.index;
                    folders.select(entry.index);
                }
                onDoubleClicked: folders.toggle(entry.index)
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Math.min(entry.depth * 18, entry.width * 0.5)
                anchors.rightMargin: 10
                spacing: 6

                MouseArea {
                    id: arrow

                    Layout.preferredWidth: 26
                    Layout.fillHeight: true
                    hoverEnabled: true
                    enabled: entry.expandable
                    cursorShape: entry.expandable ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: {
                        list.forceActiveFocus();
                        list.currentIndex = entry.index;
                        folders.toggle(entry.index);
                    }

                    LoafIcon {
                        anchors.centerIn: parent
                        visible: entry.expandable && !entry.loading
                        name: entry.failed ? "warning" : "caret-right"
                        size: 14
                        color: entry.failed ? theme.danger : (entry.selected ? theme.primaryContainerFg : theme.textMuted)
                        rotation: entry.expanded ? 90 : 0
                        Behavior on rotation {
                            enabled: theme.animate
                            NumberAnimation { duration: theme.durationNormal }
                        }
                    }

                    BusyIndicator {
                        anchors.centerIn: parent
                        width: 18
                        height: 18
                        running: entry.loading
                    }
                }

                LoafIcon {
                    name: entry.expanded && entry.depth > 0 ? "folder-open" : entry.folderIcon
                    size: 18
                    color: entry.selected ? theme.primaryContainerFg : theme.primary
                }

                Text {
                    id: label
                    Layout.fillWidth: true
                    text: entry.folderName
                    textFormat: Text.PlainText
                    font.pixelSize: theme.fs(13)
                    font.family: theme.fontFamily
                    font.weight: entry.selected || entry.depth === 0 ? Font.DemiBold : theme.fontWeight
                    color: entry.selected ? theme.primaryContainerFg : theme.textMain
                    elide: Text.ElideMiddle
                }

                LoafIcon {
                    visible: entry.selected
                    name: "check"
                    size: 16
                    color: theme.primaryContainerFg
                }
            }
        }
    }
}
