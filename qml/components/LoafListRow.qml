import QtQuick
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme

// LoafListRow -- one clickable row inside a LoafListGroup: a Material shape
// icon, a title (optional subtitle), a flexible middle slot and trailing
// controls. Hover and press use the shared menu item colors.
Item {
    id: root

    property string icon: ""
    property string title: ""
    property string subtitle: ""
    // Dimmed look for things that are saved but not available right now.
    property bool active: true
    property bool danger: false
    property int restingShape: MaterialShape.Cookie9Sided
    property int hoveredShape: MaterialShape.Cookie12Sided
    property color shapeColor: theme.primaryContainer
    property color iconColor: theme.primaryContainerFg

    // Below this width the middle slot is hidden.
    readonly property bool compact: root.width < 460
    readonly property bool hovered: rowMouse.containsMouse

    default property alias trailing: trailingSlot.data
    property alias middle: middleSlot.data
    property bool showMiddle: middleSlot.children.length > 0

    signal activated
    signal contextRequested(real x, real y)

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    implicitHeight: Math.max(64, labels.implicitHeight + 24)
    implicitWidth: 320

    Rectangle {
        anchors.fill: parent
        radius: theme.radiusM
        color: rowMouse.containsMouse ? theme.menuItemHover : "transparent"

        Behavior on color {
            enabled: theme.animate
            ColorAnimation {
                duration: theme.durationFast
            }
        }
    }

    // Above the MouseArea; only the trailing buttons take clicks.
    RowLayout {
        z: 1
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 16
        spacing: 18

        Item {
            Layout.preferredWidth: 40
            Layout.preferredHeight: 40

            MaterialShape {
                anchors.fill: parent
                shape: rowMouse.containsMouse ? root.hoveredShape : root.restingShape
                color: !root.active ? theme.surfaceContainerHighest : (root.danger ? theme.dangerContainer : root.shapeColor)
                animationDuration: theme.animate ? 350 : 0
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationNormal
                    }
                }
            }

            LoafIcon {
                anchors.centerIn: parent
                name: root.icon
                size: 20
                color: !root.active ? theme.textMuted : (root.danger ? theme.danger : root.iconColor)
            }
        }

        ColumnLayout {
            id: labels
            Layout.fillWidth: !root.showMiddle || root.compact
            Layout.preferredWidth: root.showMiddle && !root.compact ? Math.min(200, root.width * 0.28) : 0
            Layout.minimumWidth: 80
            spacing: 2

            Text {
                text: root.title
                color: root.active ? theme.textMain : theme.textMuted
                font.pixelSize: theme.fs(14)
                font.weight: theme.fw(true)
                font.family: theme.fontFamily
                elide: Text.ElideRight
                Layout.fillWidth: true
            }

            Text {
                visible: root.subtitle.length > 0 && !root.compact
                text: root.subtitle
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
                font.weight: theme.fontWeight
                font.family: theme.fontFamily
                elide: Text.ElideMiddle
                Layout.fillWidth: true
            }
        }

        RowLayout {
            id: middleSlot
            visible: root.showMiddle && !root.compact
            Layout.fillWidth: true
            spacing: 18
        }

        RowLayout {
            id: trailingSlot
            Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
            spacing: 8
        }
    }

    MouseArea {
        id: rowMouse
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor

        onClicked: function (mouse) {
            if (mouse.button === Qt.RightButton)
                root.contextRequested(mouse.x + root.x, mouse.y + root.y);
            else
                root.activated();
        }
    }
}
