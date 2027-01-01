import QtQuick
import QtQuick.Layouts
import app.loaf

Item {
    id: root

    property real from: 0.0
    property real to: 1.0
    property real stepSize: 0.01
    property real value: 0.5
    property bool formatPercent: false
    property string unit: ""
    property string customValueText: ""
    property bool showValue: true
    property string accessibleName: ""

    signal moved(real value)

    Layout.fillWidth: false
    Layout.preferredHeight: 36
    Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
    Layout.maximumWidth: Layout.preferredWidth
    implicitHeight: 36
    implicitWidth: Layout.preferredWidth

    readonly property real range: Math.max(0.0001, root.to - root.from)
    readonly property real normalized: Math.max(0.0, Math.min(1.0, (root.value - root.from) / range))

    function setValueFromX(mouseX) {
        var clampedX = Math.max(0, Math.min(trackArea.width, mouseX));
        var norm = clampedX / Math.max(1, trackArea.width);
        var rawVal = root.from + norm * root.range;
        if (root.stepSize > 0) {
            rawVal = Math.round((rawVal - root.from) / root.stepSize) * root.stepSize + root.from;
        }
        var finalVal = Math.max(root.from, Math.min(root.to, rawVal));
        if (root.value !== finalVal) {
            root.value = finalVal;
            root.moved(finalVal);
        }
    }

    function nudge(steps) {
        var size = root.stepSize > 0 ? root.stepSize : root.range / 100;
        var next = Math.max(root.from, Math.min(root.to, root.value + steps * size));
        if (root.value !== next) {
            root.value = next;
            root.moved(next);
        }
    }

    activeFocusOnTab: enabled
    Keys.onLeftPressed: nudge(Qt.application.layoutDirection === Qt.RightToLeft ? 1 : -1)
    Keys.onRightPressed: nudge(Qt.application.layoutDirection === Qt.RightToLeft ? -1 : 1)
    Keys.onDownPressed: nudge(-1)
    Keys.onUpPressed: nudge(1)

    RowLayout {
        anchors.fill: parent
        spacing: 12

        // Track
        Item {
            id: trackArea
            Layout.fillWidth: true
            Layout.preferredHeight: 36
            Layout.alignment: Qt.AlignVCenter
            opacity: root.enabled ? 1.0 : 0.38

            readonly property real handleX: root.normalized * (trackArea.width - 6)

            // Active and inactive track, each stopping 6px short of the handle.
            SideRoundedRect {
                anchors.verticalCenter: parent.verticalCenter
                height: 16
                width: Math.max(0, trackArea.handleX - 6)
                visible: width > 0
                color: theme.primary
                leftRadius: theme.scaledRadius(8)
                rightRadius: theme.scaledRadius(2)
            }
            SideRoundedRect {
                anchors.verticalCenter: parent.verticalCenter
                x: trackArea.handleX + 10
                height: 16
                width: Math.max(0, trackArea.width - x)
                visible: width > 0
                color: theme.secondaryContainer
                leftRadius: theme.scaledRadius(2)
                rightRadius: theme.scaledRadius(8)

                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    visible: parent.width > 16
                    width: 4
                    height: 4
                    radius: 2
                    color: theme.primary
                }
            }

            // Handle: the bar narrows while dragged.
            Rectangle {
                id: thumb
                x: trackArea.handleX + (4 - width) / 2
                anchors.verticalCenter: parent.verticalCenter
                width: trackMouse.pressed ? 3 : 6
                height: 30
                radius: width / 2
                color: theme.primary

                Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            }

            Rectangle {
                x: trackArea.handleX - 6
                anchors.verticalCenter: parent.verticalCenter
                width: 16
                height: 34
                radius: theme.scaledRadius(8)
                color: "transparent"
                border.width: 2
                border.color: theme.secondary
                visible: nativeBridge.keyboardNav && root.activeFocus
            }

            MouseArea {
                id: trackMouse
                anchors.fill: parent
                enabled: root.enabled
                hoverEnabled: root.enabled
                cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor

                onPressed: function(mouse) {
                    root.setValueFromX(mouse.x);
                }

                onPositionChanged: function(mouse) {
                    if (pressed) {
                        root.setValueFromX(mouse.x);
                    }
                }
            }
        }

        // Value label shown while dragging
        Rectangle {
            visible: root.showValue
            Layout.alignment: Qt.AlignVCenter
            Layout.preferredHeight: 26
            Layout.preferredWidth: Math.max(50, valText.implicitWidth + 14)
            Layout.minimumWidth: 50
            implicitWidth: Layout.preferredWidth
            radius: theme.pillRadius(width, height)
            color: theme.surfaceContainerHighest

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

            Text {
                id: valText
                anchors.centerIn: parent
                text: root.customValueText.length > 0 ? root.customValueText
                    : (root.formatPercent ? (Math.round(root.value * 100) + "%") : (root.value.toString() + root.unit))
                color: theme.textMain
                font.pixelSize: theme.fs(11)
                font.bold: true
                font.family: theme.fontFamily
            }
        }
    }

    Accessible.role: Accessible.Slider
    Accessible.name: root.accessibleName.length > 0 ? root.accessibleName : qsTr("Slider")
    Accessible.description: valText.text
    Accessible.onIncreaseAction: root.nudge(1)
    Accessible.onDecreaseAction: root.nudge(-1)
}
