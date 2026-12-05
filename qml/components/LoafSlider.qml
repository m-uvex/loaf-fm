import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme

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

    property bool compact: false
    Layout.fillWidth: false
    implicitHeight: Math.max(36, Math.round(theme.fs(11) * 2.2 + 12))
    Layout.preferredHeight: implicitHeight
    Layout.preferredWidth: compact ? 170 : 260
    Layout.maximumWidth: Layout.preferredWidth
    implicitWidth: Layout.preferredWidth

    activeFocusOnTab: enabled
    function stepBy(delta) {
        var step = root.stepSize > 0 ? root.stepSize : (root.range / 20.0);
        var next = Math.max(root.from, Math.min(root.to, root.value + delta * step));
        if (root.stepSize > 0)
            next = Math.round((next - root.from) / root.stepSize) * root.stepSize + root.from;
        next = Math.max(root.from, Math.min(root.to, next));
        if (root.value !== next) {
            root.value = next;
            root.moved(next);
        }
    }
    Keys.onLeftPressed: function (event) {
        stepBy(-1);
        event.accepted = true;
    }
    Keys.onRightPressed: function (event) {
        stepBy(1);
        event.accepted = true;
    }
    Keys.onPressed: function (event) {
        if (event.key === Qt.Key_Home) {
            if (root.value !== root.from) {
                root.value = root.from;
                root.moved(root.from);
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_End) {
            if (root.value !== root.to) {
                root.value = root.to;
                root.moved(root.to);
            }
            event.accepted = true;
        }
    }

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

    RowLayout {
        anchors.fill: parent
        spacing: 12

        // Track
        Item {
            id: trackArea
            Layout.fillWidth: true
            Layout.preferredHeight: 36
            Layout.alignment: Qt.AlignVCenter
            opacity: root.enabled ? 1.0 : 0.4

            readonly property real handleX: root.normalized * (trackArea.width - 6)

            // Inactive track (full width)
            Rectangle {
                id: bgTrack
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                height: 16
                radius: theme.scaledRadius(8)
                color: theme.surfaceContainerHighest
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationNormal
                    }
                }

                // Active track, with the M3 Expressive gap before the thumb
                Rectangle {
                    id: fillTrack
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.max(0, trackArea.handleX - 3)
                    radius: theme.scaledRadius(8)
                    color: theme.primary

                    Behavior on color {
                        enabled: theme.animate
                        ColorAnimation {
                            duration: theme.durationFast
                        }
                    }
                }
            }

            // Thumb
            Rectangle {
                id: thumb
                x: trackArea.handleX
                anchors.verticalCenter: parent.verticalCenter
                // M3 Expressive: the bar handle narrows while dragged.
                width: trackMouse.pressed ? 3 : 6
                height: trackMouse.pressed ? 32 : (trackMouse.containsMouse ? 30 : 26)
                radius: width / 2
                color: theme.primary

                Behavior on width {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
                Behavior on height {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationFast
                    }
                }

                // Focus halo
                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width + 12
                    height: parent.height + 6
                    radius: theme.scaledRadius(6)
                    color: theme.primary
                    opacity: trackMouse.pressed ? 0.22 : ((trackMouse.containsMouse || root.activeFocus) ? 0.16 : 0.0)

                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: 120
                        }
                    }
                }
            }

            MouseArea {
                id: trackMouse
                anchors.fill: parent
                enabled: root.enabled
                hoverEnabled: root.enabled
                cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor

                onPressed: function (mouse) {
                    root.setValueFromX(mouse.x);
                }

                onPositionChanged: function (mouse) {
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

            Behavior on color {
                enabled: theme.animate
                ColorAnimation {
                    duration: theme.durationNormal
                }
            }

            Text {
                id: valText
                anchors.centerIn: parent
                text: root.customValueText.length > 0 ? root.customValueText : (root.formatPercent ? (Math.round(root.value * 100) + "%") : (root.value.toString() + root.unit))
                color: theme.textMain
                font.pixelSize: theme.fs(11)
                font.bold: true
                font.family: theme.fontFamily
            }
        }
    }

    Accessible.role: Accessible.Slider
    Accessible.name: root.accessibleName.length > 0 ? root.accessibleName : qsTr("Slider")
}
