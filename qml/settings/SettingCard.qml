import QtQuick
import QtQuick.Layouts
import app.loaf

// SettingCard -- collapsible category: a header over a segmented list of rows.
Item {
    id: root

    property string title: ""
    property string subtitle: ""
    property string icon: ""
    property bool collapsible: true
    property bool collapsed: false
    property alias headerActions: headerActionsSlot.data

    readonly property bool isCompact: (typeof settingsView !== "undefined" && settingsView.isCompact) || root.width < 460
    property real padding: 16

    default property alias content: innerCol.content

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    implicitHeight: cardLayout.implicitHeight
    implicitWidth: 200

    ColumnLayout {
        id: cardLayout
        anchors.fill: parent
        spacing: 0

        Item {
            id: headerItem
            visible: root.title.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(40, headerRow.implicitHeight + 8)
            Layout.bottomMargin: root.collapsed ? 0 : 8
            Behavior on Layout.bottomMargin { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

            Rectangle {
                anchors.fill: parent
                radius: theme.radiusM
                color: headerMouse.containsMouse && root.collapsible ? theme.hoverOverlay : "transparent"
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            MouseArea {
                id: headerMouse
                anchors.fill: parent
                enabled: root.collapsible
                hoverEnabled: root.collapsible
                cursorShape: root.collapsible ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (root.collapsible)
                        root.collapsed = !root.collapsed;
                }
            }

            RowLayout {
                id: headerRow
                z: 1
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: root.padding
                anchors.rightMargin: root.padding
                anchors.verticalCenter: parent.verticalCenter
                spacing: 12

                LoafIcon {
                    visible: root.icon.length > 0
                    name: root.icon
                    size: root.isCompact ? 18 : 20
                    color: theme.primary
                    Layout.alignment: Qt.AlignVCenter
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 3
                    Layout.alignment: Qt.AlignVCenter

                    Text {
                        text: root.title
                        color: theme.textMain
                        font.pixelSize: theme.fs(14)
                        font.weight: Font.Medium
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }

                    Text {
                        // Card subtitles are hidden; rows carry the detail.
                        visible: false
                        text: root.subtitle
                        color: theme.textMuted
                        font.pixelSize: theme.fs(12)
                        lineHeight: 1.15
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }
                }

                RowLayout {
                    id: headerActionsSlot
                    spacing: 8
                    Layout.alignment: Qt.AlignVCenter
                }

                LoafIcon {
                    visible: root.collapsible
                    name: "caret-down"
                    size: 14
                    color: theme.textMuted
                    rotation: root.collapsed ? -90 : 0
                    Layout.alignment: Qt.AlignVCenter

                    Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                }
            }
        }

        // Body clips to an animated height so collapsing slides instead of snapping.
        Item {
            id: bodyClip
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.preferredHeight: root.collapsed ? 0 : innerCol.implicitHeight
            implicitHeight: Layout.preferredHeight
            clip: animating
            // Not just the height: hidden rows have none, so a body emptied by a
            // search and hidden for it could never grow back.
            visible: !root.collapsed || Layout.preferredHeight > 0.5
            property bool animating: false

            Behavior on Layout.preferredHeight {
                enabled: theme.animate
                SequentialAnimation {
                    PropertyAction { target: bodyClip; property: "animating"; value: true }
                    NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
                    PropertyAction { target: bodyClip; property: "animating"; value: false }
                }
            }

            LoafSegmentColumn {
                id: innerCol
                width: parent.width
                height: implicitHeight
                verticalPadding: root.isCompact ? 10 : 12
                horizontalPadding: root.padding
                opacity: root.collapsed ? 0 : 1
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }
        }
    }
}
