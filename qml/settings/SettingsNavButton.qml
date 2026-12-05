pragma ComponentBehavior: Bound

import QtQuick
import Loaf.Theme
import Loaf.Components

// Navigation rail button shared by main settings tabs and the pinned About tab.
Item {
    id: root

    required property string tabId
    required property string iconName
    required property string label
    required property bool isCurrent
    required property bool compact
    property bool hovered: false
    property int matchCount: 0
    property bool showSearchMatches: false
    property bool showPressedTint: true

    signal clicked
    signal hoverChanged(bool isHovered, Item anchorItem)

    height: 44

    Rectangle {
        x: 12
        width: root.compact ? 44 : (root.width - 24)
        height: 44
        radius: theme.scaledRadius(mouse.pressed ? 14 : 22)
        Behavior on radius {
            enabled: theme.animate
            SpringAnimation {
                spring: theme.springFast
                damping: theme.springFastDamping
            }
        }
        color: (root.showPressedTint && mouse.pressed) ? theme.secondaryContainer : ((root.hovered && !root.isCurrent) ? theme.hoverOverlay : "transparent")
        Behavior on color {
            enabled: theme.animate && root.hovered && !root.isCurrent
            ColorAnimation {
                duration: theme.durationFast
            }
        }
        Behavior on width {
            enabled: theme.animate
            NumberAnimation {
                duration: 160
                easing.type: Easing.OutCubic
            }
        }
    }

    Item {
        id: iconContainer
        x: 12
        width: 44
        height: 44
        scale: mouse.pressed ? 0.88 : (root.hovered ? 1.08 : 1.0)
        Behavior on scale {
            enabled: theme.animate
            SpringAnimation {
                spring: theme.springFast
                damping: theme.springFastDamping
            }
        }

        LoafIcon {
            anchors.centerIn: parent
            name: root.iconName
            size: 20
            color: root.isCurrent ? theme.primaryContainerFg : (root.hovered ? theme.textMain : theme.textMuted)
            Behavior on color {
                enabled: theme.animate
                ColorAnimation {
                    duration: theme.durationFast
                }
            }
        }

        Rectangle {
            visible: root.compact && root.showSearchMatches && root.matchCount > 0
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: 4
            anchors.rightMargin: 4
            width: 8
            height: 8
            radius: theme.scaledRadius(4)
            color: root.isCurrent ? theme.textMain : theme.primary
        }
    }

    Text {
        anchors.left: iconContainer.right
        anchors.leftMargin: 8
        anchors.right: badgeContainer.visible ? badgeContainer.left : parent.right
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        visible: !root.compact
        text: root.label
        color: root.isCurrent ? theme.primaryContainerFg : (root.hovered ? theme.textMain : theme.textMuted)
        font.pixelSize: theme.fs(13)
        font.bold: root.isCurrent
        font.family: theme.fontFamily
        elide: Text.ElideRight
        Behavior on color {
            enabled: theme.animate
            ColorAnimation {
                duration: theme.durationFast
            }
        }
    }

    Rectangle {
        id: badgeContainer
        visible: !root.compact && root.showSearchMatches && root.matchCount > 0
        anchors.right: parent.right
        anchors.rightMargin: 16
        anchors.verticalCenter: parent.verticalCenter
        radius: theme.pillRadius(width, height)
        color: root.isCurrent ? theme.surfaceContainerHighest : theme.primaryContainer
        implicitHeight: 20
        implicitWidth: badgeTxt.implicitWidth + 10

        Text {
            id: badgeTxt
            anchors.centerIn: parent
            text: root.matchCount.toString()
            color: root.isCurrent ? theme.textMain : theme.primaryContainerFg
            font.pixelSize: theme.fs(10)
            font.bold: true
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: root.hoverChanged(true, mouse)
        onExited: root.hoverChanged(false, mouse)
        onClicked: root.clicked()
    }
}
